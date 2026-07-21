import Foundation

/// The persisted body + re-anchoring metadata for each comment, stored in a
/// single HTML-comment block. Ordinary documents keep it at EOF; Autobahn
/// backlogs keep it immediately before the first lane so card moves cannot
/// carry document metadata with the final card:
///
/// ```
/// <!--mkdn-comments
/// {"v":1,"comments":[{"id":"k7","body":"…","quote":"…","prefix":"…","suffix":"…"}]}
/// -->
/// ```
///
/// The block is an HTML comment so it stays invisible in every markdown
/// renderer and survives round-trips. Bodies/quotes are arbitrary text, so the
/// JSON is escaped to guarantee it can never contain `-->` — which would
/// terminate the comment early. We also escape bare `--`, which CommonMark
/// ≥0.30 permits but older CommonMark and strict HTML/XML parsers forbid inside
/// comment content; the cost is nil and the portability is worth it. Agents
/// read comments by grepping `mkdn-comments`.
enum CommentSidecar {
    enum Placement: Equatable {
        case trailing
        case beforeHeading
    }

    struct Decoded {
        let entries: [Entry]
        let blockRange: Range<String.Index>
        let placement: Placement
    }

    /// One message in a comment's thread. A nil `author` is the document owner
    /// (rendered as "You"); agents replying through `mkdn comments reply` must
    /// supply a name.
    struct Reply: Equatable, Codable, Identifiable {
        var id: String
        var author: String?
        var body: String

        init(id: String, body: String, author: String? = nil) {
            self.id = id
            self.author = author
            self.body = body
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            author = try container.decodeIfPresent(String.self, forKey: .author)
            body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
        }
    }

    /// One comment's durable data, keyed to its anchor pair by `id`.
    struct Entry: Equatable, Codable {
        var id: String
        var body: String
        /// Who wrote the comment; nil is the document owner (rendered as "You").
        var author: String?
        /// The comment's thread, in conversation order. nil (never emitted as
        /// `[]`) when there is no thread, so threadless entries encode as before.
        var replies: [Reply]? // swiftlint:disable:this discouraged_optional_collection
        /// The exact commented text (TextQuote), refreshed from intact anchors
        /// on save and used to re-anchor after an external edit breaks them.
        var quote: String
        /// Short text immediately before/after the quote, for disambiguating a
        /// non-unique quote during re-anchoring.
        var prefix: String
        var suffix: String
        /// v2 TextPositionSelector — start/end offsets into the normalized anchor
        /// tape, captured at creation. A *hint* used only to disambiguate when the
        /// quote+context still matches more than once (W3C calls the position
        /// selector "very brittle"), never the primary locator. nil for v1 entries.
        var start: Int?
        var end: Int?
        /// Version of the text normalizer the quote/prefix/suffix/offsets were
        /// recorded under, so a future normalizer change can re-anchor rather than
        /// silently mismatch. nil for v1 entries.
        var norm: Int?

        init(
            id: String,
            body: String,
            author: String? = nil,
            replies: [Reply]? = nil, // swiftlint:disable:this discouraged_optional_collection
            quote: String = "",
            prefix: String = "",
            suffix: String = "",
            start: Int? = nil,
            end: Int? = nil,
            norm: Int? = nil
        ) {
            self.id = id
            self.body = body
            self.author = author
            self.replies = replies
            self.quote = quote
            self.prefix = prefix
            self.suffix = suffix
            self.start = start
            self.end = end
            self.norm = norm
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
            author = try container.decodeIfPresent(String.self, forKey: .author)
            replies = try container.decodeIfPresent([Reply].self, forKey: .replies)
            quote = try container.decodeIfPresent(String.self, forKey: .quote) ?? ""
            prefix = try container.decodeIfPresent(String.self, forKey: .prefix) ?? ""
            suffix = try container.decodeIfPresent(String.self, forKey: .suffix) ?? ""
            start = try container.decodeIfPresent(Int.self, forKey: .start)
            end = try container.decodeIfPresent(Int.self, forKey: .end)
            norm = try container.decodeIfPresent(Int.self, forKey: .norm)
        }

        // `encode(to:)` is synthesized: it emits the non-optional fields and uses
        // `encodeIfPresent` for the optionals, so an absent start/end/norm writes
        // no key — a v1 entry re-encodes byte-for-byte as before (guarded by
        // `v1EntryOmitsV2Keys`). Only `init(from:)` is hand-written, to default
        // absent strings to "".
    }

    /// The sidecar format version, written into the block. There is one comment
    /// format: the writer always emits the content-anchor fields
    /// (quote/prefix/suffix/start/end/norm). Resolution gates on `norm`, not this
    /// version, so nothing branches on it — it's a marker, pinned at 1. A legacy
    /// entry lacking `norm` simply orphans on resolve.
    static let currentVersion = 1

    /// TextQuote context kept on each side of the quote (prefix/suffix), in
    /// characters. Shared by every capture path so the v1 (raw-source) and v2
    /// (rendered-tape) windows can't drift apart. ~32 per W3C/Hypothes.is.
    static let contextLength = 32

    static let blockOpen = "<!--mkdn-comments"
    static let blockClose = "-->"

    private struct Wrapper: Codable {
        let v: Int // swiftlint:disable:this identifier_name
        let comments: [Entry]
    }

    /// Render entries as the sidecar block text (no surrounding newlines). The
    /// caller decides placement/spacing in the document.
    static func encode(_ entries: [Entry]) -> String {
        let wrapper = Wrapper(v: currentVersion, comments: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let json: String = if let data = try? encoder.encode(wrapper), let text = String(data: data, encoding: .utf8) {
            escape(text)
        } else {
            "{\"v\":\(currentVersion),\"comments\":[]}"
        }
        return "\(blockOpen)\n\(json)\n\(blockClose)"
    }

    /// Find and decode the sidecar block in `raw`, returning the parsed entries
    /// and the block's raw range (so the parser can strip it). Returns nil when
    /// there is no block or its JSON is unreadable.
    ///
    /// Match the last valid marker so prose or code that merely mentions the
    /// marker cannot shadow the real metadata block.
    static func decode(from raw: String) -> Decoded? {
        // Scan marker candidates from last to first and return the first that is a
        // real sidecar: decodable JSON in a supported location. This skips a
        // shadow marker the user wrote in prose or a code example.
        var searchEnd = raw.endIndex
        while let openRange = raw.range(of: blockOpen, options: .backwards, range: raw.startIndex ..< searchEnd) {
            searchEnd = openRange.lowerBound // next iteration considers earlier candidates
            // Escaped JSON never contains "-->", so the first close after the
            // marker is the true terminator.
            guard let closeRange = raw.range(of: blockClose, range: openRange.upperBound ..< raw.endIndex) else {
                continue
            }
            let tail = raw[closeRange.upperBound...]
            let placement: Placement
            if isTrailingMetadata(tail) {
                placement = .trailing
            } else if isImmediatelyBeforeLevelTwoHeading(tail) {
                placement = .beforeHeading
            } else {
                continue
            }
            // The extracted text still holds the `>`/`-` escapes; JSONDecoder
            // restores them to `>`/`-` natively, so no inverse step is needed.
            let jsonText = String(raw[openRange.upperBound ..< closeRange.lowerBound])
            guard let data = jsonText.data(using: .utf8),
                  let wrapper = try? JSONDecoder().decode(Wrapper.self, from: data)
            else {
                continue
            }
            return Decoded(
                entries: wrapper.comments,
                blockRange: openRange.lowerBound ..< closeRange.upperBound,
                placement: placement
            )
        }
        return nil
    }

    /// Whether everything after the sidecar's close is "trailing metadata" — only
    /// whitespace and complete HTML comments. Lets a user keep their own trailing
    /// `<!-- … -->` after the sidecar without detaching their comments, while
    /// still rejecting a marker block followed by real prose or a fence close.
    private static func isTrailingMetadata(_ tail: Substring) -> Bool {
        var rest = tail
        while true {
            rest = rest.drop(while: \.isWhitespace)
            guard !rest.isEmpty else { return true }
            // HTML comments can't contain "-->", so the first one closes this tag.
            guard rest.hasPrefix("<!--"), let close = rest.range(of: "-->") else { return false }
            rest = rest[close.upperBound...]
        }
    }

    private static func isImmediatelyBeforeLevelTwoHeading(_ tail: Substring) -> Bool {
        tail.drop(while: \.isWhitespace).hasPrefix("## ")
    }

    /// Move an existing sidecar immediately before an exact level-two heading.
    /// Used by Autobahn backlogs to keep comments in-file but outside every card.
    static func moveBeforeHeading(_ heading: String, in raw: String) -> String {
        guard let decoded = decode(from: raw) else { return raw }
        var document = removingBlock(from: raw, decoded: decoded)
        guard let insertionIndex = levelTwoHeadingStart(heading, in: document) else {
            return raw
        }

        let before = document[..<insertionIndex]
        let prefix = if before.isEmpty || before.hasSuffix("\n\n") {
            ""
        } else if before.hasSuffix("\n") {
            "\n"
        } else {
            "\n\n"
        }
        document.insert(
            contentsOf: prefix + encode(decoded.entries) + "\n\n",
            at: insertionIndex
        )
        return document
    }

    static func removingBlock(from raw: String, decoded: Decoded) -> String {
        var removalRange = decoded.blockRange
        while removalRange.lowerBound > raw.startIndex {
            let previous = raw.index(before: removalRange.lowerBound)
            guard raw[previous].isNewline else { break }
            removalRange = previous ..< removalRange.upperBound
        }
        while removalRange.upperBound < raw.endIndex,
              raw[removalRange.upperBound].isNewline
        {
            removalRange = removalRange.lowerBound ..< raw.index(after: removalRange.upperBound)
        }
        var document = raw
        document.removeSubrange(removalRange)
        if !document.isEmpty {
            document.insert(
                contentsOf: removalRange.upperBound < raw.endIndex ? "\n\n" : "\n",
                at: removalRange.lowerBound
            )
        }
        return document
    }

    private static func levelTwoHeadingStart(_ heading: String, in raw: String) -> String.Index? {
        var lineStart = raw.startIndex
        while lineStart < raw.endIndex {
            let newline = raw[lineStart...].firstIndex(of: "\n") ?? raw.endIndex
            let line = raw[lineStart ..< newline].trimmingCharacters(in: .whitespacesAndNewlines)
            if line == "## \(heading)" { return lineStart }
            guard newline < raw.endIndex else { break }
            lineStart = raw.index(after: newline)
        }
        return nil
    }

    // MARK: - Authoring

    /// A short random base-36 id (anchor-attribute safe: no quotes/`<>`/spaces).
    static func randomID() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        // `alphabet` is a non-empty literal, so `randomElement()` always succeeds.
        return String((0 ..< 5).map { _ in alphabet.randomElement()! }) // swiftlint:disable:this force_unwrapping
    }

    /// An id not already used by an entry (or any of its replies) in `raw`.
    static func uniqueID(in raw: String) -> String {
        let entries = decode(from: raw)?.entries ?? []
        let used = Set(entries.map(\.id) + entries.flatMap { ($0.replies ?? []).map(\.id) })
        for _ in 0 ..< 100 {
            let id = randomID()
            if !used.contains(id) { return id }
        }
        let base = randomID()
        var suffix = 1
        var id = base
        while used.contains(id) {
            id = "\(base)\(suffix)"
            suffix += 1
        }
        return id
    }

    /// Insert or replace `entry` (by id) in `raw`'s sidecar block, creating the
    /// block at the end of the document if none exists yet.
    static func upsert(_ entry: Entry, into raw: String) -> String {
        guard let decoded = decode(from: raw) else {
            var trimmed = raw
            while let last = trimmed.last, last.isNewline {
                trimmed.removeLast()
            }
            let separator = trimmed.isEmpty ? "" : "\n\n"
            return trimmed + separator + encode([entry]) + "\n"
        }
        var entries = decoded.entries.filter { $0.id != entry.id }
        entries.append(entry)
        var result = raw
        result.replaceSubrange(decoded.blockRange, with: encode(entries))
        return result
    }

    /// Append a reply to the thread of the entry with `commentID`, returning the
    /// updated document text and the new reply's id. nil when no entry has that
    /// id (the document is untouched).
    static func addReply(
        to commentID: String, body: String, author: String?, in raw: String
    ) -> (raw: String, replyID: String)? {
        guard let decoded = decode(from: raw),
              let index = decoded.entries.firstIndex(where: { $0.id == commentID })
        else {
            return nil
        }
        var entries = decoded.entries
        let replyID = uniqueID(in: raw)
        entries[index].replies = (entries[index].replies ?? [])
            + [Reply(id: replyID, body: body, author: author)]
        var result = raw
        result.replaceSubrange(decoded.blockRange, with: encode(entries))
        return (result, replyID)
    }

    /// Remove the entry with `id` (no-op if absent), removing the block and its
    /// trailing blank line when no entries remain. Removes orphaned entries too.
    static func remove(id: String, from raw: String) -> String {
        guard let decoded = decode(from: raw) else { return raw }
        let entries = decoded.entries.filter { $0.id != id }
        guard entries.count != decoded.entries.count else { return raw }
        var result = raw
        guard !entries.isEmpty else {
            return removingBlock(from: raw, decoded: decoded)
        }
        result.replaceSubrange(decoded.blockRange, with: encode(entries))
        return result
    }

    // MARK: - `-->`-safe escaping

    /// Replace every `>` and `-` with their JSON `\uXXXX` escapes so the encoded
    /// text can never form `-->` (hard requirement) or bare `--` (defensive).
    /// JSONDecoder restores them transparently, so no inverse step is needed.
    private static func escape(_ json: String) -> String {
        json
            .replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "-", with: "\\u002d")
    }
}
