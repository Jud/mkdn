import Foundation
import Testing
@testable import mkdnLib

@Suite("DocumentState Autobahn integration")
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
    private static func makeState() throws -> (DocumentState, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mkdn-autobahn-state-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("BACKLOG.md")
        try backlog.write(to: url, atomically: true, encoding: .utf8)
        let state = DocumentState()
        try state.loadFile(at: url)
        state.fileWatcher.stopWatching()
        return (state, url)
    }

    @Test("a valid BACKLOG.md exposes Board mode without requiring a server")
    @MainActor func exposesBoardMode() throws {
        let (state, url) = try Self.makeState()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(state.isAutobahnBoardAvailable)
        #expect(!state.isAutobahnServerRunning)

        state.switchMode(to: .board)

        #expect(state.viewMode == .board)
        #expect(state.modeOverlayLabel == "Board")
        #expect(!state.canShowMinimap)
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
}
