import Foundation
import Testing
@testable import mkdnLib

@Suite("Autobahn board document")
struct AutobahnBoardDocumentTests {
    private let backlog = """
    # Product backlog

    ## Now

    ## Sprint note

    Protect the reading experience while this work is underway.

    ## RAMS-009 · Fix external refresh

    - **Status:** blocked on reproduction
    - **Size:** S

    ### Why

    Readers should never lose their place.

    ## TASK-010 · Ship quiet lanes

    - **Status:** open
    - **Size:** M
    - **Tags:** viewer, native

    ### Why

    The backlog should feel like a document.

    ## Next

    ## TASK-011 · Focused card editing

    - **Status:** planned
    - **Size:** S

    ### Why

    Make precise changes without opening the whole editor.

    ## Later

    ## TASK-008 · Retired experiment

    - **Status:** retired 2026-07-20
    - **Size:** XS
    """

    @Test("parses configured lanes, arbitrary card prefixes, pinned notes, and shipped state")
    func parsesBoard() {
        let board = AutobahnBoardDocument(source: backlog)

        #expect(board.isValid)
        #expect(board.lanes.map(\.name) == ["Now", "Next", "Later", "Shipped"])
        #expect(board.lanes[0].cards.map(\.id) == ["RAMS-009", "TASK-010"])
        #expect(board.lanes[3].cards.map(\.id) == ["TASK-008"])
        #expect(board.cards.first { $0.id == "RAMS-009" }?.isBlocked == true)
        #expect(board.cards.first { $0.id == "TASK-010" }?.tags == ["viewer", "native"])
        #expect(board.cards.first { $0.id == "TASK-010" }?.summary == "The backlog should feel like a document.")
        #expect(board.pinnedNotes.map(\.title) == ["Sprint note"])
    }

    @Test("focused editing replaces only the selected raw card block")
    func replacesCard() throws {
        let board = AutobahnBoardDocument(source: backlog)
        let raw = try #require(board.rawMarkdown(forCardID: "TASK-010"))
        let edited = raw.replacingOccurrences(of: "- **Size:** M", with: "- **Size:** L")
            .replacingOccurrences(of: "Ship quiet lanes", with: "Polish quiet lanes")

        let updated = try board.replacingCard(id: "TASK-010", with: edited)

        #expect(updated.contains("## TASK-010 · Polish quiet lanes"))
        #expect(updated.contains("- **Size:** L"))
        #expect(updated.contains("## RAMS-009 · Fix external refresh"))
        #expect(updated.contains("## TASK-011 · Focused card editing"))
    }

    @Test("focused editing refuses a changed card identity")
    func refusesChangedIdentity() throws {
        let board = AutobahnBoardDocument(source: backlog)
        let raw = try #require(board.rawMarkdown(forCardID: "TASK-010"))
            .replacingOccurrences(of: "TASK-010", with: "TASK-999")

        #expect(throws: AutobahnBoardError.cardIDChanged) {
            try board.replacingCard(id: "TASK-010", with: raw)
        }
    }

    @Test("moving a card preserves its source bytes and supports precise placement")
    func movesCard() throws {
        let board = AutobahnBoardDocument(source: backlog)
        let originalRaw = try #require(board.rawMarkdown(forCardID: "TASK-010"))
            .trimmingCharacters(in: .newlines)

        let moved = try board.movingCard(
            id: "TASK-010",
            toLane: "Next",
            beforeCardID: "TASK-011"
        )
        let reparsed = AutobahnBoardDocument(source: moved)

        #expect(reparsed.lanes[0].cards.map(\.id) == ["RAMS-009"])
        #expect(reparsed.lanes[1].cards.map(\.id) == ["TASK-010", "TASK-011"])
        #expect(reparsed.rawMarkdown(forCardID: "TASK-010")?.contains(originalRaw) == true)
    }

    @Test("shipped cards are derived and cannot be moved")
    func shippedIsReadOnly() {
        let board = AutobahnBoardDocument(source: backlog)

        #expect(throws: AutobahnBoardError.shippedIsReadOnly) {
            try board.movingCard(id: "TASK-008", toLane: "Now")
        }
    }

    @Test("shipped markers match whole verdict words")
    func shippedMarkersUseWordBoundaries() throws {
        let source = backlog.replacingOccurrences(
            of: "## TASK-010 · Ship quiet lanes",
            with: "## TASK-010 · Undone follow-up"
        ).replacingOccurrences(of: "- **Status:** open", with: "- **Status:** doneish")
        let card = try #require(
            AutobahnBoardDocument(source: source).cards.first { $0.id == "TASK-010" }
        )

        #expect(!card.isDone)
    }

    @Test("new card mints the next configured prefix and appends a focused template")
    func addsCard() throws {
        let board = AutobahnBoardDocument(source: backlog)
        let creation = try board.addingCard(toLane: "Next")
        let reparsed = AutobahnBoardDocument(source: creation.source)

        #expect(creation.id == "TASK-012")
        #expect(reparsed.lanes[1].cards.map(\.id) == ["TASK-011", "TASK-012"])
        #expect(reparsed.rawMarkdown(forCardID: creation.id)?.contains("### Done means") == true)
    }

    @Test("an edited new-card draft is inserted only after save")
    func addsEditedDraft() throws {
        let board = AutobahnBoardDocument(source: backlog)
        let draft = try board.addingCard(toLane: "Next")
        let projected = AutobahnBoardDocument(source: draft.source)
        let raw = try #require(projected.rawMarkdown(forCardID: draft.id))
            .replacingOccurrences(of: "Untitled card", with: "A deliberate title")

        let saved = try board.addingCard(rawMarkdown: raw, toLane: "Next")
        let reparsed = AutobahnBoardDocument(source: saved.source)

        #expect(!board.source.contains(draft.id))
        #expect(reparsed.cards.first { $0.id == draft.id }?.title == "A deliberate title")
    }

    @Test("loads partial configuration next to the backlog")
    func loadsConfiguration() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mkdn-autobahn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let backlogURL = directory.appendingPathComponent("roadmap.md")
        let configURL = directory.appendingPathComponent("autobahn.config.json")
        try "".write(to: backlogURL, atomically: true, encoding: .utf8)
        try #"{"backlog":"roadmap.md","lanes":["Doing","Soon"],"port":6123}"#
            .write(to: configURL, atomically: true, encoding: .utf8)

        let configuration = AutobahnConfiguration.load(forBacklogURL: backlogURL)

        #expect(configuration.backlog == "roadmap.md")
        #expect(configuration.lanes == ["Doing", "Soon"])
        #expect(configuration.prefix == "TASK")
        #expect(configuration.port == 6_123)
        #expect(configuration.matchesBacklogFile(backlogURL))
    }
}
