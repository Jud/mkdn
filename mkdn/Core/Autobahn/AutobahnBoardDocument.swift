import Foundation

/// A source-preserving projection of an Autobahn backlog.
///
/// Cards retain their exact Markdown ranges so lightweight board interactions can
/// rewrite one whole card block without serializing the rest of the document.
public struct AutobahnBoardDocument {
    public let source: String
    public let configuration: AutobahnConfiguration
    public let lanes: [AutobahnLane]
    public let pinnedNotes: [AutobahnPinnedNote]
    public let isValid: Bool

    private let cardRanges: [String: Range<String.Index>]
    private let laneSectionEnds: [String: String.Index]

    public init(source: String, configuration: AutobahnConfiguration = .defaults) {
        self.source = source
        self.configuration = configuration

        let lines = Self.sourceLines(in: source)
        let headings = lines.enumerated().compactMap { offset, line -> ParsedHeading? in
            guard let title = Self.levelTwoTitle(in: line.text) else { return nil }
            return ParsedHeading(lineIndex: offset, title: title)
        }
        let canonicalLaneNames = configuration.lanes.reduce(into: [String: String]()) {
            $0[$1.lowercased()] = $1
        }

        var foundLaneNames = Set<String>()
        var currentLane: String?
        var parsedCards: [AutobahnCard] = []
        var notes: [AutobahnPinnedNote] = []
        var ranges: [String: Range<String.Index>] = [:]
        var duplicateCardID = false

        for (headingOffset, heading) in headings.enumerated() {
            let line = lines[heading.lineIndex]
            let rangeEnd = headingOffset + 1 < headings.count
                ? lines[headings[headingOffset + 1].lineIndex].fullRange.lowerBound
                : source.endIndex
            let blockRange = line.fullRange.lowerBound ..< rangeEnd

            if let lane = canonicalLaneNames[heading.title.lowercased()] {
                currentLane = lane
                foundLaneNames.insert(lane.lowercased())
                continue
            }

            if let cardHeading = Self.cardHeading(from: heading.title), let currentLane {
                let rawBlock = String(source[blockRange])
                let body = String(source[line.fullRange.upperBound ..< rangeEnd])
                let status = Self.field(named: "Status", in: rawBlock)
                let isDone = Self.isDone(title: cardHeading.title, status: status)
                let displayLane = isDone ? "Shipped" : currentLane
                let card = AutobahnCard(
                    id: cardHeading.id,
                    title: cardHeading.title,
                    lane: displayLane,
                    sourceLane: currentLane,
                    status: status,
                    size: Self.field(named: "Size", in: rawBlock),
                    tags: Self.tags(in: rawBlock),
                    summary: Self.summary(in: body),
                    markdownBody: body,
                    isDone: isDone,
                    isBlocked: status?.lowercased().hasPrefix("blocked") == true
                )
                parsedCards.append(card)
                if ranges[card.id] == nil {
                    ranges[card.id] = blockRange
                } else {
                    duplicateCardID = true
                }
                continue
            }

            if currentLane?.lowercased() == configuration.lanes.first?.lowercased() {
                let rawBlock = String(source[blockRange])
                notes.append(
                    AutobahnPinnedNote(
                        title: heading.title,
                        markdown: rawBlock,
                        summary: Self.summary(in: rawBlock)
                    )
                )
            }
        }

        let presentedLanes = configuration.lanes
            + (configuration.lanes.contains(where: { $0.caseInsensitiveCompare("Shipped") == .orderedSame })
                ? [] : ["Shipped"])
        lanes = presentedLanes.map { name in
            AutobahnLane(
                name: name,
                cards: parsedCards.filter { $0.lane.caseInsensitiveCompare(name) == .orderedSame }
            )
        }
        pinnedNotes = notes
        cardRanges = ranges
        laneSectionEnds = Self.laneSectionEnds(
            in: source,
            lines: lines,
            configuration: configuration
        )
        isValid = !configuration.lanes.isEmpty
            && configuration.lanes.allSatisfy { foundLaneNames.contains($0.lowercased()) }
            && !duplicateCardID
    }

    public var cards: [AutobahnCard] {
        lanes.flatMap(\.cards)
    }

    public func rawMarkdown(forCardID id: String) -> String? {
        guard let range = cardRanges[id] else { return nil }
        return String(source[range])
    }

    /// Replaces exactly one card block after confirming its identity did not change.
    public func replacingCard(id: String, with rawMarkdown: String) throws -> String {
        guard isValid else { throw AutobahnBoardError.invalidBoard }
        guard let range = cardRanges[id] else { throw AutobahnBoardError.cardNotFound(id) }

        let headings = Self.sourceLines(in: rawMarkdown).compactMap { line in
            Self.levelTwoTitle(in: line.text)
        }
        guard headings.count == 1,
              let replacementHeading = headings.first,
              let parsed = Self.cardHeading(from: replacementHeading)
        else {
            throw AutobahnBoardError.invalidCardMarkdown
        }
        guard parsed.id == id else { throw AutobahnBoardError.cardIDChanged }

        var updated = source
        let replacement = Self.normalizedBlock(rawMarkdown, atEnd: range.upperBound == source.endIndex)
        updated.replaceSubrange(range, with: replacement)
        return updated
    }

    /// Moves a whole source block into a writable lane, optionally before another card.
    public func movingCard(
        id: String,
        toLane lane: String,
        beforeCardID: String? = nil
    ) throws -> String {
        guard isValid else { throw AutobahnBoardError.invalidBoard }
        guard let card = cards.first(where: { $0.id == id }),
              let range = cardRanges[id]
        else {
            throw AutobahnBoardError.cardNotFound(id)
        }
        guard !card.isDone else { throw AutobahnBoardError.shippedIsReadOnly }
        guard let canonicalLane = configuration.lanes.first(where: {
            $0.caseInsensitiveCompare(lane) == .orderedSame
        })
        else {
            throw AutobahnBoardError.laneNotFound(lane)
        }

        let block = String(source[range])
        var withoutCard = source
        withoutCard.removeSubrange(range)
        let reparsed = AutobahnBoardDocument(source: withoutCard, configuration: configuration)

        let insertionIndex: String.Index
        if let beforeCardID {
            guard let target = reparsed.cards.first(where: { $0.id == beforeCardID }),
                  target.sourceLane.caseInsensitiveCompare(canonicalLane) == .orderedSame,
                  let targetRange = reparsed.cardRanges[beforeCardID]
            else {
                throw AutobahnBoardError.invalidDropTarget
            }
            insertionIndex = targetRange.lowerBound
        } else {
            guard let laneEnd = reparsed.laneSectionEnds[canonicalLane.lowercased()] else {
                throw AutobahnBoardError.laneNotFound(canonicalLane)
            }
            insertionIndex = laneEnd
        }

        return Self.inserting(block: block, into: withoutCard, at: insertionIndex)
    }

    /// Adds Autobahn's lightweight card template to a writable lane.
    public func addingCard(toLane lane: String) throws -> AutobahnCardCreation {
        guard isValid else { throw AutobahnBoardError.invalidBoard }
        guard let canonicalLane = configuration.lanes.first(where: {
            $0.caseInsensitiveCompare(lane) == .orderedSame
        }), let insertionIndex = laneSectionEnds[canonicalLane.lowercased()]
        else {
            throw AutobahnBoardError.laneNotFound(lane)
        }

        let nextNumber = cards.compactMap { Self.cardNumber($0.id, prefix: configuration.prefix) }
            .max().map { $0 + 1 } ?? 1
        let identifier = "\(configuration.prefix)-\(String(format: "%03d", nextNumber))"
        let block = """
        ## \(identifier) · Untitled card

        - **Status:** Planned
        - **Size:** S
        - **Tags:**

        ### Why

        What changes for the reader?

        ### Spec

        - Describe the smallest useful version.

        ### Done means

        - The outcome is visible in the Markdown source.
        """
        let updated = Self.inserting(block: block, into: source, at: insertionIndex)
        return AutobahnCardCreation(id: identifier, source: updated)
    }

    /// Inserts an edited new-card draft, retaining the ID minted by the current board.
    public func addingCard(rawMarkdown: String, toLane lane: String) throws -> AutobahnCardCreation {
        let draft = try addingCard(toLane: lane)
        let headings = Self.sourceLines(in: rawMarkdown).compactMap { line in
            Self.levelTwoTitle(in: line.text)
        }
        guard headings.count == 1,
              let heading = headings.first,
              let parsed = Self.cardHeading(from: heading)
        else {
            throw AutobahnBoardError.invalidCardMarkdown
        }
        guard parsed.id == draft.id else { throw AutobahnBoardError.cardIDChanged }
        guard let insertionIndex = laneSectionEnds[lane.lowercased()] else {
            throw AutobahnBoardError.laneNotFound(lane)
        }
        let updated = Self.inserting(block: rawMarkdown, into: source, at: insertionIndex)
        return AutobahnCardCreation(id: parsed.id, source: updated)
    }
}

public struct AutobahnLane: Identifiable {
    public var id: String {
        name
    }

    public let name: String
    public let cards: [AutobahnCard]
}

public struct AutobahnCard: Identifiable {
    public let id: String
    public let title: String
    public let lane: String
    public let sourceLane: String
    public let status: String?
    public let size: String?
    public let tags: [String]
    public let summary: String
    public let markdownBody: String
    public let isDone: Bool
    public let isBlocked: Bool
}

public struct AutobahnPinnedNote: Identifiable {
    public var id: String {
        title
    }

    public let title: String
    public let markdown: String
    public let summary: String
}

public struct AutobahnCardCreation {
    public let id: String
    public let source: String
}

public enum AutobahnBoardError: LocalizedError, Equatable {
    case invalidBoard
    case cardNotFound(String)
    case invalidCardMarkdown
    case cardIDChanged
    case laneNotFound(String)
    case shippedIsReadOnly
    case invalidDropTarget
    case unsavedChanges
    case cardChangedExternally

    public var errorDescription: String? {
        switch self {
        case .invalidBoard: "This file is not a valid Autobahn backlog."
        case let .cardNotFound(id): "Card \(id) no longer exists."
        case .invalidCardMarkdown: "A card must contain exactly one level-two card heading."
        case .cardIDChanged: "The card ID cannot be changed in the focused editor."
        case let .laneNotFound(lane): "Lane \(lane) no longer exists."
        case .shippedIsReadOnly: "Shipped is derived from Markdown and cannot be reordered."
        case .invalidDropTarget: "That card is not in the destination lane."
        case .unsavedChanges: "Save or discard the open editor changes first."
        case .cardChangedExternally: "This card changed on disk."
        }
    }
}

// MARK: - Parsing

private extension AutobahnBoardDocument {
    struct SourceLine {
        let text: String
        let fullRange: Range<String.Index>
    }

    struct ParsedHeading {
        let lineIndex: Int
        let title: String
    }

    struct CardHeading {
        let id: String
        let title: String
    }

    static func sourceLines(in source: String) -> [SourceLine] {
        guard !source.isEmpty else { return [] }
        var lines: [SourceLine] = []
        var start = source.startIndex
        while start < source.endIndex {
            let newline = source[start...].firstIndex(of: "\n")
            let contentEnd = newline ?? source.endIndex
            let fullEnd = newline.map { source.index(after: $0) } ?? source.endIndex
            var text = String(source[start ..< contentEnd])
            if text.last == "\r" { text.removeLast() }
            lines.append(SourceLine(text: text, fullRange: start ..< fullEnd))
            start = fullEnd
        }
        return lines
    }

    static func levelTwoTitle(in line: String) -> String? {
        guard line.hasPrefix("## "), !line.hasPrefix("### ") else { return nil }
        let title = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }

    static func cardHeading(from heading: String) -> CardHeading? {
        guard let separator = heading.firstIndex(of: "·")
        else {
            return nil
        }
        let identifier = heading[..<separator].trimmingCharacters(in: .whitespaces)
        guard let dash = identifier.lastIndex(of: "-") else { return nil }
        let prefix = identifier[..<dash]
        let number = identifier[identifier.index(after: dash)...]
        guard !prefix.isEmpty,
              prefix.first?.isLetter == true,
              prefix.allSatisfy({ $0.isUppercase || $0.isNumber }),
              !number.isEmpty,
              number.allSatisfy(\.isNumber)
        else {
            return nil
        }
        let title = heading[heading.index(after: separator)...]
            .trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return CardHeading(id: identifier, title: title)
    }

    static func field(named name: String, in block: String) -> String? {
        for line in block.components(separatedBy: .newlines) {
            var candidate = line.trimmingCharacters(in: .whitespaces)
            if candidate.hasPrefix("- ") || candidate.hasPrefix("* ") {
                candidate.removeFirst(2)
            }
            guard candidate.hasPrefix("**"),
                  let closing = candidate.dropFirst(2).range(of: "**")
            else {
                continue
            }
            let label = candidate[candidate.index(candidate.startIndex, offsetBy: 2) ..< closing.lowerBound]
                .trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            guard label.caseInsensitiveCompare(name) == .orderedSame else { continue }
            var value = candidate[closing.upperBound...]
                .trimmingCharacters(in: .whitespaces)
            if value.hasPrefix(":") {
                value.removeFirst()
                value = value.trimmingCharacters(in: .whitespaces)
            }
            return value.isEmpty ? nil : value
        }
        return nil
    }

    static func tags(in block: String) -> [String] {
        guard let value = field(named: "Tags", in: block) else { return [] }
        return value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func summary(in markdown: String) -> String {
        let lines = markdown.components(separatedBy: .newlines)
        var whyIndex: Int?
        for (index, line) in lines.enumerated()
            where line.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("### Why") == .orderedSame
        {
            whyIndex = index + 1
            break
        }

        let candidates = whyIndex.map { Array(lines.dropFirst($0)) } ?? lines
        for line in candidates {
            var text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("#") { if whyIndex != nil { break } else { continue } }
            if text.hasPrefix("- **") || text.hasPrefix("* **") || text.isEmpty { continue }
            if text.hasPrefix("- ") || text.hasPrefix("* ") { text.removeFirst(2) }
            text = text.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
            return String(text.prefix(180))
        }
        return ""
    }

    static func isDone(title: String, status: String?) -> Bool {
        if title.range(
            of: #"\b(SHIPPED|DONE|RETRACTED|RETIRED)\b"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        return status?.range(
            of: #"^(done|shipped|resolved|retracted|retired|sent|superseded)\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    static func laneSectionEnds(
        in source: String,
        lines: [SourceLine],
        configuration: AutobahnConfiguration
    ) -> [String: String.Index] {
        let laneNames = Set(configuration.lanes.map { $0.lowercased() })
        let laneHeadings = lines.enumerated().compactMap { offset, line -> (Int, String)? in
            guard let title = levelTwoTitle(in: line.text), laneNames.contains(title.lowercased())
            else { return nil }
            return (offset, title.lowercased())
        }
        var result: [String: String.Index] = [:]
        for (index, heading) in laneHeadings.enumerated() where result[heading.1] == nil {
            let nextStart = index + 1 < laneHeadings.count
                ? lines[laneHeadings[index + 1].0].fullRange.lowerBound
                : source.endIndex
            result[heading.1] = nextStart
        }
        return result
    }

    static func normalizedBlock(_ block: String, atEnd: Bool) -> String {
        var normalized = block
        while normalized.last == "\n" || normalized.last == "\r" {
            normalized.removeLast()
        }
        return normalized + (atEnd ? "\n" : "\n\n")
    }

    static func inserting(block: String, into source: String, at index: String.Index) -> String {
        var core = block
        while core.last == "\n" || core.last == "\r" {
            core.removeLast()
        }

        let before = source[..<index]
        let after = source[index...]
        let prefix = if before.isEmpty || before.hasSuffix("\n\n") {
            ""
        } else if before.hasSuffix("\n") {
            "\n"
        } else {
            "\n\n"
        }
        let suffix = after.isEmpty ? "\n" : "\n\n"

        var updated = source
        updated.insert(contentsOf: prefix + core + suffix, at: index)
        return updated
    }

    static func cardNumber(_ id: String, prefix: String) -> Int? {
        guard id.hasPrefix("\(prefix)-") else { return nil }
        return Int(id.dropFirst(prefix.count + 1))
    }
}
