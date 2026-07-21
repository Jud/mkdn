import Foundation
import Testing
@testable import mkdnLib

@Suite("DocumentState Autobahn integration", .serialized)
struct DocumentStateAutobahnTests {
    private static let backlog = """
    # Backlog

    ## Now

    ## TASK-001 · First card

    - **Status:** open
    - **Size:** S

    ### Why

    Keep the source primary.

    ## Next

    ## TASK-002 · Second card

    - **Status:** planned

    ## Later
    """

    @MainActor
    private static func makeState(
        fileName: String = "BACKLOG.md",
        content: String = backlog,
        configuration: String? = nil
    ) throws -> (DocumentState, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mkdn-autobahn-state-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName)
        try content.write(to: url, atomically: true, encoding: .utf8)
        if let configuration {
            try configuration.write(
                to: directory.appendingPathComponent("autobahn.config.json"),
                atomically: true,
                encoding: .utf8
            )
        }
        let state = DocumentState()
        try state.loadFile(at: url)
        state.fileWatcher.stopWatching()
        return (state, url)
    }

    @Test("a schema-valid BACKLOG.md opens directly as a board without a server")
    @MainActor func exposesBoardMode() throws {
        let (state, url) = try Self.makeState()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(state.isAutobahnBoardAvailable)
        #expect(!state.isAutobahnServerRunning)
        #expect(state.viewMode == .board)
        #expect(!state.canShowMinimap)
    }

    @Test("an ordinary Markdown filename does not auto-detect as Autobahn")
    @MainActor func rejectsNonBacklogFilename() throws {
        let (state, url) = try Self.makeState(fileName: "PLAN.md")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(!state.isAutobahnBoardAvailable)
        #expect(state.viewMode == .previewOnly)
    }

    @Test("a canonical backlog missing its lane schema stays a Markdown document")
    @MainActor func rejectsInvalidBacklogSchema() throws {
        let invalid = Self.backlog.replacingOccurrences(of: "## Later", with: "## Someday")
        let (state, url) = try Self.makeState(content: invalid)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(!state.isAutobahnBoardAvailable)
        #expect(state.viewMode == .previewOnly)
    }

    @Test("an explicitly configured backlog and lane schema opens as a board")
    @MainActor func detectsConfiguredBacklog() throws {
        let content = """
        # Roadmap

        ## Doing

        ## WORK-001 · Configured card

        - **Status:** open

        ## Soon
        """
        let config = #"{"backlog":"roadmap.md","lanes":["Doing","Soon"]}"#
        let (state, url) = try Self.makeState(
            fileName: "roadmap.md",
            content: content,
            configuration: config
        )
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(state.isAutobahnBoardAvailable)
        #expect(state.viewMode == .board)
    }

    @Test("card edits write the latest backlog and update in-memory content")
    @MainActor func editsCard() throws {
        let (state, url) = try Self.makeState()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let board = AutobahnBoardDocument(source: state.markdownContent)
        let original = try #require(board.rawMarkdown(forCardID: "TASK-001"))
        let edited = original.replacingOccurrences(of: "First card", with: "Edited card")

        try state.updateAutobahnCard(
            id: "TASK-001",
            rawMarkdown: edited,
            expectedRawMarkdown: original
        )

        let onDisk = try String(contentsOf: url, encoding: .utf8)
        #expect(onDisk == state.markdownContent)
        #expect(onDisk.contains("## TASK-001 · Edited card"))
        #expect(!state.hasUnsavedChanges)
    }

    @Test("board comments migrate from EOF into the ignored preamble")
    @MainActor func storesCommentsBeforeFirstLane() throws {
        let legacy = CommentSidecar.upsert(
            CommentSidecar.Entry(id: "legacy", body: "Existing note."),
            into: Self.backlog
        )
        let (state, url) = try Self.makeState(content: legacy)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        _ = state.addComment(
            CommentSelector(
                quote: "source",
                prefix: "the ",
                suffix: " primary",
                start: 9,
                end: 15,
                norm: AnchorTape.normalizationVersion
            ),
            body: "Keep this clear."
        )

        let onDisk = try String(contentsOf: url, encoding: .utf8)
        let marker = try #require(onDisk.range(of: CommentSidecar.blockOpen))
        let firstLane = try #require(onDisk.range(of: "## Now"))
        let board = AutobahnBoardDocument(source: onDisk)

        #expect(marker.lowerBound < firstLane.lowerBound)
        #expect(board.cards.map(\.id) == ["TASK-001", "TASK-002"])
        #expect(CommentDocument.parse(onDisk).entries.count == 2)
    }

    @Test("pinned card edits and creation persist to the Markdown backlog")
    @MainActor func editsAndCreatesPinnedCards() throws {
        let source = Self.backlog.replacingOccurrences(
            of: "## Now\n",
            with: "## Now\n\n## This week\n\nKeep launch calm.\n"
        )
        let (state, url) = try Self.makeState(content: source)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let original = try #require(
            AutobahnBoardDocument(source: state.markdownContent).pinnedNotes.first?.markdown
        )

        try state.updateAutobahnPinnedNote(
            at: 0,
            rawMarkdown: original.replacingOccurrences(of: "launch calm", with: "launch focused"),
            expectedRawMarkdown: original
        )
        try state.addAutobahnPinnedNote(rawMarkdown: "## Decision\n\nKeep Markdown primary.")

        let onDisk = try String(contentsOf: url, encoding: .utf8)
        let board = AutobahnBoardDocument(source: onDisk)
        #expect(board.pinnedNotes.map(\.title) == ["This week", "Decision"])
        #expect(onDisk.contains("Keep launch focused."))
        #expect(!state.hasUnsavedChanges)
    }

    @Test("a pinned card draft detects an external edit")
    @MainActor func detectsPinnedCardConflict() throws {
        let source = Self.backlog.replacingOccurrences(
            of: "## Now\n",
            with: "## Now\n\n## This week\n\nKeep launch calm.\n"
        )
        let (state, url) = try Self.makeState(content: source)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let original = try #require(
            AutobahnBoardDocument(source: state.markdownContent).pinnedNotes.first?.markdown
        )
        try source.replacingOccurrences(of: "launch calm", with: "external focus")
            .write(to: url, atomically: true, encoding: .utf8)

        #expect(throws: AutobahnBoardError.pinnedNoteChangedExternally) {
            try state.updateAutobahnPinnedNote(
                at: 0,
                rawMarkdown: original.replacingOccurrences(of: "launch calm", with: "my focus"),
                expectedRawMarkdown: original
            )
        }
    }

    @Test("pinned card order persists to the Markdown backlog")
    @MainActor func reordersPinnedCards() throws {
        let source = Self.backlog.replacingOccurrences(
            of: "## Now\n",
            with: "## Now\n\n## This week\n\nKeep launch calm.\n\n## Decision\n\nKeep Markdown primary.\n"
        )
        let (state, url) = try Self.makeState(content: source)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let expected = try #require(
            AutobahnBoardDocument(source: state.markdownContent).pinnedNotes.last?.markdown
        )
        try state.moveAutobahnPinnedNote(
            from: 1,
            to: 0,
            expectedRawMarkdown: expected
        )

        let onDisk = try String(contentsOf: url, encoding: .utf8)
        let board = AutobahnBoardDocument(source: onDisk)
        let decisionRange = try #require(onDisk.range(of: "## Decision"))
        let thisWeekRange = try #require(onDisk.range(of: "## This week"))
        #expect(board.pinnedNotes.map(\.title) == ["Decision", "This week"])
        #expect(decisionRange.lowerBound < thisWeekRange.lowerBound)
        #expect(!state.hasUnsavedChanges)
    }

    @Test("focused card conflicts can load latest or keep the draft")
    @MainActor func resolvesFocusedConflict() throws {
        let (state, url) = try Self.makeState()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let original = try #require(
            AutobahnBoardDocument(source: state.markdownContent)
                .rawMarkdown(forCardID: "TASK-001")
        )
        let external = Self.backlog.replacingOccurrences(
            of: "- **Status:** open",
            with: "- **Status:** blocked externally"
        )
        try external.write(to: url, atomically: true, encoding: .utf8)

        #expect(throws: AutobahnBoardError.cardChangedExternally) {
            try state.updateAutobahnCard(
                id: "TASK-001",
                rawMarkdown: original.replacingOccurrences(of: "First card", with: "My draft"),
                expectedRawMarkdown: original
            )
        }

        let latest = try state.reloadAutobahnCardMarkdown(id: "TASK-001")
        #expect(latest.contains("blocked externally"))
        #expect(state.markdownContent.contains("blocked externally"))

        let myDraft = latest.replacingOccurrences(of: "First card", with: "My draft")
        try "# intervening write\n\n## Now\n\n## TASK-001 · Changed again\n\n- **Status:** open\n\n## Next\n\n## Later"
            .write(to: url, atomically: true, encoding: .utf8)
        try state.updateAutobahnCard(
            id: "TASK-001",
            rawMarkdown: myDraft,
            expectedRawMarkdown: latest,
            allowOverwriteIfChanged: true
        )

        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(saved.contains("## TASK-001 · My draft"))
        #expect(saved.contains("blocked externally"))
    }

    @Test("board mutations refuse to commit side-by-side unsaved changes")
    @MainActor func refusesUnsavedEditorChanges() throws {
        let (state, url) = try Self.makeState()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        state.markdownContent += "\nunsaved"

        #expect(throws: AutobahnBoardError.unsavedChanges) {
            try state.moveAutobahnCard(id: "TASK-001", toLane: "Next")
        }

        #expect(try String(contentsOf: url, encoding: .utf8) == Self.backlog)
    }

    @Test("board reloads external Markdown changes when the document is unchanged")
    @MainActor func reloadsExternalBoardChanges() throws {
        let (state, url) = try Self.makeState()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        state.switchMode(to: .board)
        let external = Self.backlog.replacingOccurrences(
            of: "## TASK-002 · Second card",
            with: "## TASK-002 · Changed externally"
        )
        try external.write(to: url, atomically: true, encoding: .utf8)

        #expect(state.reloadAutobahnBoardFromDiskIfSafe())
        #expect(state.markdownContent.contains("Changed externally"))
        #expect(!state.hasUnsavedChanges)
    }

    @Test("board keeps its loaded snapshot through a transient missing file")
    @MainActor func preservesBoardDuringTransientMissingFile() throws {
        let (state, url) = try Self.makeState()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        state.switchMode(to: .board)
        let loaded = state.markdownContent
        try FileManager.default.removeItem(at: url)

        #expect(!state.reloadAutobahnBoardFromDiskIfSafe())
        #expect(state.markdownContent == loaded)

        let external = Self.backlog.replacingOccurrences(
            of: "## TASK-002 · Second card",
            with: "## TASK-002 · Recreated externally"
        )
        try external.write(to: url, atomically: true, encoding: .utf8)

        #expect(state.reloadAutobahnBoardFromDiskIfSafe())
        #expect(state.markdownContent.contains("Recreated externally"))
    }

    @Test("board preserves unsaved document edits instead of auto-reloading")
    @MainActor func preservesUnsavedDocumentEdits() throws {
        let (state, url) = try Self.makeState()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        state.switchMode(to: .board)
        state.markdownContent += "\nlocal unsaved edit"
        try Self.backlog.replacingOccurrences(of: "First card", with: "External card")
            .write(to: url, atomically: true, encoding: .utf8)

        #expect(!state.reloadAutobahnBoardFromDiskIfSafe())
        #expect(state.markdownContent.hasSuffix("local unsaved edit"))
        #expect(!state.markdownContent.contains("External card"))
    }
}
