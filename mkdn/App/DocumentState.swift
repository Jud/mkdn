#if os(macOS)
    import AppKit
    import SwiftUI
    import UniformTypeIdentifiers

    /// Per-window document state, observable across the view hierarchy.
    ///
    /// Each window creates its own `DocumentState` instance to manage the
    /// lifecycle of a single Markdown document: file I/O, editing, view mode,
    /// and file-change detection.
    @MainActor
    @Observable
    public final class DocumentState {
        // MARK: - File State

        /// The URL of the currently open Markdown file.
        public var currentFileURL: URL?

        /// The kind of file currently loaded (markdown, source code, or plain text).
        public var fileKind: FileKind = .markdown

        /// Raw text content of the open file.
        public var markdownContent = ""

        /// Baseline text from the last load or save, used for unsaved-changes detection.
        public private(set) var lastSavedContent = ""

        /// Whether the editor text diverges from the last-saved content.
        public var hasUnsavedChanges: Bool {
            markdownContent != lastSavedContent
        }

        /// Whether the on-disk file has changed since last load.
        public var isFileOutdated: Bool {
            fileWatcher.isOutdated
        }

        /// Changes for every file-system event so a later event can retry a
        /// refresh even when an earlier event already marked the file outdated.
        var fileChangeGeneration: UInt64 {
            fileWatcher.changeGeneration
        }

        /// Owned file watcher instance; started on load, paused around saves.
        let fileWatcher = FileWatcher()

        // MARK: - Load Generation

        /// Monotonic counter incremented on each `loadFile()` call.
        /// Used to disambiguate block IDs across document loads.
        public private(set) var loadGeneration: UInt64 = 0

        // MARK: - View Rebuild Generation

        /// Identity nonce for the markdown preview's NSView. Bumped only by the
        /// test harness (see ``rebuildDocumentView()``) to force a cold
        /// `makeNSView`; stays `0` in normal use so production view identity is
        /// stable.
        public private(set) var viewRebuildGeneration: UInt64 = 0

        // MARK: - View Mode

        /// Current display mode: preview, editing, or an Autobahn board projection.
        public var viewMode: ViewMode = .previewOnly

        // MARK: - Autobahn Projection

        /// Config resolved beside the current backlog.
        public private(set) var autobahnConfiguration = AutobahnConfiguration.defaults

        /// Whether the current file parses as the configured Autobahn backlog.
        public private(set) var isAutobahnBoardAvailable = false

        /// Whether the configured local server answered for this exact backlog.
        public private(set) var isAutobahnServerRunning = false

        @ObservationIgnored private var autobahnProbeTask: Task<Void, Never>?

        // MARK: - Mode Overlay State

        /// Label text for the ephemeral mode transition overlay.
        public var modeOverlayLabel: String?

        // MARK: - Entrance Gate

        /// Whether the loading gate is active (waiting for viewport overlays).
        var isLoadingGateActive = false

        // MARK: - Sidebar Layout State

        /// Whether the sidebar panel is visible.
        public var isSidebarVisible = false

        /// Whether the comment sidebar (right-docked) is visible.
        public var isCommentSidebarVisible = false

        /// Whether the comment sidebar can mount: a loaded markdown document in
        /// preview-only mode. The toggle command's enablement and the view's
        /// mount condition both derive from this, so they can't drift apart.
        public var canShowCommentSidebar: Bool {
            currentFileURL != nil && fileKind == .markdown && viewMode == .previewOnly
        }

        /// Whether the document minimap replaces the slim marker track in the gutter.
        public var isMinimapVisible = false

        /// Whether the minimap toggle is meaningful for the rendered Markdown surface.
        public var canShowMinimap: Bool {
            currentFileURL != nil && fileKind == .markdown && viewMode != .board
        }

        /// Current sidebar width in points.
        public var sidebarWidth: CGFloat = 240

        /// Minimum sidebar width in points.
        static let minSidebarWidth: CGFloat = 160

        /// Maximum sidebar width in points.
        static let maxSidebarWidth: CGFloat = 400

        public init() {}

        // MARK: - Methods

        /// Force the markdown preview's `NSViewRepresentable` to be torn down and
        /// recreated — a fresh `makeNSView` / cold first paint — by changing its
        /// SwiftUI identity. Used by the test harness to reproduce cold
        /// first-paint rendering bugs in-session; not called in normal operation.
        public func rebuildDocumentView() {
            viewRebuildGeneration &+= 1
        }

        /// Load a file from the given URL.
        public func loadFile(at url: URL) throws {
            loadGeneration &+= 1
            let content = try String(contentsOf: url, encoding: .utf8)
            if currentFileURL == url, markdownContent == content {
                // Same file, unchanged content — skip the re-render to avoid an
                // overlay flash, but still consume the change signal: without
                // this the watcher's outdated flag stays set, the orb wedges
                // on, and later genuine changes never re-trigger a reload
                // (the orb only reacts to the flag's false→true transition).
                fileWatcher.acknowledge()
                return
            }
            let isNewDocument = currentFileURL != url
            autobahnProbeTask?.cancel()
            currentFileURL = url
            fileKind = url.fileKind ?? .plainText
            markdownContent = content
            lastSavedContent = content
            updateAutobahnProjection(
                for: url,
                content: content,
                autoSelectBoard: isNewDocument,
                probeServer: true
            )
            fileWatcher.watch(url: url)
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        }

        /// Save the current content back to the file.
        public func saveFile() throws {
            guard let url = currentFileURL else { return }
            fileWatcher.pauseForSave()
            defer { fileWatcher.resumeAfterSave() }
            try markdownContent.write(to: url, atomically: true, encoding: .utf8)
            lastSavedContent = markdownContent
            updateAutobahnProjection(
                for: url,
                content: markdownContent,
                autoSelectBoard: false,
                probeServer: false
            )
        }

        // MARK: - Comments

        /// Add a comment anchored by content: store `selector` (a normalized
        /// quote + context captured against the rendered text) and `body` in the
        /// EOF sidecar, no inline markers. Updates the content (re-renders) and
        /// auto-persists the sidecar (see ``persistCommentChange()``). Returns
        /// the new comment's id so the caller can reveal it.
        @discardableResult
        public func addComment(_ selector: CommentSelector, body: String) -> String {
            let id = CommentSidecar.uniqueID(in: markdownContent)
            var entry = CommentSidecar.Entry(id: id, body: body)
            entry.setAnchor(selector)
            // Capture `entry` so the same id lands in memory and on disk.
            mutateComments { CommentSidecar.upsert(entry, into: $0) }
            return id
        }

        /// Rewrite a comment's body in the sidecar, looked up by id. False if no
        /// entry has that id.
        @discardableResult
        public func editComment(id: String, newBody: String) -> Bool {
            mutateComments { content in
                guard let decoded = CommentSidecar.decode(from: content),
                      let index = decoded.entries.firstIndex(where: { $0.id == id })
                else { return nil }
                var entries = decoded.entries
                entries[index].body = newBody
                var updated = content
                updated.replaceSubrange(decoded.blockRange, with: CommentSidecar.encode(entries))
                return updated
            }
        }

        /// Append a reply to a comment's thread. In-app replies carry no author
        /// (rendered as "You"); agent replies arrive through `mkdn comments reply`
        /// with a name. False if no entry has that id.
        @discardableResult
        public func addReply(toCommentID id: String, body: String) -> Bool {
            // Mint the reply id once so the in-memory and on-disk writes are
            // identical (CommentSidecar.addReply would generate a fresh id per
            // call, and this edit runs against both the memory and disk copies).
            let reply = CommentSidecar.Reply(
                id: CommentSidecar.uniqueID(in: markdownContent), body: body, author: nil
            )
            return mutateComments { content in
                guard let decoded = CommentSidecar.decode(from: content),
                      let index = decoded.entries.firstIndex(where: { $0.id == id })
                else { return nil }
                var entries = decoded.entries
                entries[index].replies = (entries[index].replies ?? []) + [reply]
                var updated = content
                updated.replaceSubrange(decoded.blockRange, with: CommentSidecar.encode(entries))
                return updated
            }
        }

        /// Delete a comment's sidecar entry by id (works even when the comment is
        /// orphaned). False if no entry has that id.
        @discardableResult
        public func deleteComment(id: String) -> Bool {
            mutateComments { content in
                let updated = CommentSidecar.remove(id: id, from: content)
                return updated != content ? updated : nil
            }
        }

        /// Apply a comment-sidecar edit to the in-memory document (so the rail
        /// re-renders) and persist it durably — but persist by re-applying the
        /// SAME edit to the file's *current on-disk* content, never our in-memory
        /// copy. Comments are annotations, so writing the whole in-memory document
        /// would (a) commit body edits the user hasn't saved and (b) clobber an
        /// external change that landed since we loaded. Re-applying only the
        /// sidecar delta to the latest disk content avoids both: the body stays
        /// the user's to save, and a concurrent agent/editor write survives (the
        /// still-pending reload reconciles in-memory afterward). Returns false
        /// when the edit doesn't apply in memory (e.g. unknown id).
        @discardableResult
        private func mutateComments(_ edit: (String) -> String?) -> Bool {
            guard let edited = edit(markdownContent) else { return false }
            let next = canonicalCommentPlacement(in: edited)
            markdownContent = next
            persistSidecarEdit(edit)
            return true
        }

        /// Persist a sidecar edit by re-applying it to the file's current on-disk
        /// content. No-op when no file is open or the edit doesn't apply there;
        /// surfaces a failed write instead of dropping it silently.
        private func persistSidecarEdit(_ edit: (String) -> String?) {
            guard let url = currentFileURL else { return }
            do {
                let onDisk = try String(contentsOf: url, encoding: .utf8)
                guard let edited = edit(onDisk) else { return }
                let written = canonicalCommentPlacement(in: edited)
                fileWatcher.pauseForSave()
                defer { fileWatcher.resumeAfterSave() }
                try written.write(to: url, atomically: true, encoding: .utf8)
                // When nothing else diverges (no unsaved body edits, no external
                // change) the write equals our in-memory doc — keep the saved
                // baseline current so it doesn't read as dirty.
                if markdownContent == written { lastSavedContent = written }
            } catch {
                modeOverlayLabel = "Save failed"
            }
        }

        private func canonicalCommentPlacement(in content: String) -> String {
            guard isAutobahnBoardAvailable,
                  let firstLane = autobahnConfiguration.lanes.first
            else { return content }
            return CommentSidecar.moveBeforeHeading(firstLane, in: content)
        }

        /// Reload the file from disk.
        public func reloadFile() throws {
            guard let url = currentFileURL else { return }
            try loadFile(at: url)
        }

        /// Refresh an active Autobahn board from its Markdown source without
        /// overwriting unsaved document edits. Focused card drafts live outside
        /// `markdownContent`, so they remain intact and retain conflict checking.
        @discardableResult
        public func reloadAutobahnBoardFromDiskIfSafe() -> Bool {
            guard viewMode == .board,
                  currentFileURL != nil,
                  !hasUnsavedChanges
            else { return false }

            let previousContent = markdownContent
            do {
                try reloadFile()
            } catch {
                // A file-system event can arrive during an atomic replacement,
                // after the old path disappears but before the new one lands.
                // Keep the board's loaded snapshot and let the next event retry.
                fileWatcher.acknowledge()
                return false
            }
            return markdownContent != previousContent
        }

        /// Save the current content to a new file location chosen by the user.
        public func saveAs() {
            let panel = NSSavePanel()
            if let mdType = UTType(filenameExtension: "md") {
                panel.allowedContentTypes = [mdType]
            }
            panel.canCreateDirectories = true

            if let currentURL = currentFileURL {
                panel.directoryURL = currentURL.deletingLastPathComponent()
                panel.nameFieldStringValue = currentURL.lastPathComponent
            }

            guard panel.runModal() == .OK, let url = panel.url else { return }

            fileWatcher.pauseForSave()
            defer { fileWatcher.resumeAfterSave() }

            do {
                try markdownContent.write(to: url, atomically: true, encoding: .utf8)
                currentFileURL = url
                lastSavedContent = markdownContent
                updateAutobahnProjection(
                    for: url,
                    content: markdownContent,
                    autoSelectBoard: true,
                    probeServer: true
                )
                fileWatcher.watch(url: url)
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
            } catch {
                modeOverlayLabel = "Save failed"
            }
        }

        /// Switch view mode and trigger the ephemeral overlay.
        public func switchMode(to mode: ViewMode) {
            guard mode != .board || isAutobahnBoardAvailable else { return }
            viewMode = mode
            switch mode {
            case .previewOnly:
                modeOverlayLabel = "Preview"
            case .sideBySide:
                modeOverlayLabel = "Edit"
            case .board:
                modeOverlayLabel = "Board"
            }
        }

        /// Replace one card's exact Markdown block and persist it atomically.
        public func updateAutobahnCard(
            id: String,
            rawMarkdown: String,
            expectedRawMarkdown: String,
            allowOverwriteIfChanged: Bool = false
        ) throws {
            try applyAutobahnEdit { board in
                if !allowOverwriteIfChanged,
                   board.rawMarkdown(forCardID: id) != expectedRawMarkdown
                {
                    throw AutobahnBoardError.cardChangedExternally
                }
                return try (board.replacingCard(id: id, with: rawMarkdown), ())
            }
        }

        /// Reload one card from the latest on-disk backlog and reconcile the board view.
        public func reloadAutobahnCardMarkdown(id: String) throws -> String {
            let disk = try readAutobahnFromDisk()
            guard let raw = disk.board.rawMarkdown(forCardID: id) else {
                throw AutobahnBoardError.cardNotFound(id)
            }
            adoptAutobahnDiskContent(disk)
            return raw
        }

        /// Replace one pinned card while protecting its focused draft from
        /// external edits.
        public func updateAutobahnPinnedNote(
            at index: Int,
            rawMarkdown: String,
            expectedRawMarkdown: String,
            allowOverwriteIfChanged: Bool = false
        ) throws {
            try applyAutobahnEdit { board in
                guard board.pinnedNotes.indices.contains(index) else {
                    throw AutobahnBoardError.pinnedNoteNotFound
                }
                let current = board.pinnedNotes[index].markdown
                if !allowOverwriteIfChanged, current != expectedRawMarkdown {
                    throw AutobahnBoardError.pinnedNoteChangedExternally
                }
                return try (board.replacingPinnedNote(at: index, with: rawMarkdown), ())
            }
        }

        /// Reload one pinned card from the latest on-disk backlog and reconcile
        /// the board without discarding an open draft.
        public func reloadAutobahnPinnedNoteMarkdown(at index: Int) throws -> String {
            let disk = try readAutobahnFromDisk()
            guard disk.board.pinnedNotes.indices.contains(index) else {
                throw AutobahnBoardError.pinnedNoteNotFound
            }
            let raw = disk.board.pinnedNotes[index].markdown
            adoptAutobahnDiskContent(disk)
            return raw
        }

        /// Persist a new pinned card only after its focused draft is saved.
        public func addAutobahnPinnedNote(rawMarkdown: String) throws {
            try applyAutobahnEdit { board in
                try (board.addingPinnedNote(rawMarkdown: rawMarkdown), ())
            }
        }

        /// Reorder pins in Markdown. The first pin is presented as the board banner.
        public func moveAutobahnPinnedNote(
            from sourceIndex: Int,
            to destinationIndex: Int,
            expectedRawMarkdown: String
        ) throws {
            try applyAutobahnEdit { board in
                guard board.pinnedNotes.indices.contains(sourceIndex) else {
                    throw AutobahnBoardError.pinnedNoteNotFound
                }
                if board.pinnedNotes[sourceIndex].markdown != expectedRawMarkdown {
                    throw AutobahnBoardError.pinnedNoteChangedExternally
                }
                return try (
                    board.movingPinnedNote(from: sourceIndex, to: destinationIndex),
                    ()
                )
            }
        }

        /// Move one whole card block to a lane or before another card.
        public func moveAutobahnCard(
            id: String,
            toLane lane: String,
            beforeCardID: String? = nil
        ) throws {
            try applyAutobahnEdit { board in
                try (board.movingCard(id: id, toLane: lane, beforeCardID: beforeCardID), ())
            }
        }

        /// Persist a new-card draft after its focused edit is complete.
        public func addAutobahnCard(rawMarkdown: String, toLane lane: String) throws {
            try applyAutobahnEdit { board in
                let creation = try board.addingCard(rawMarkdown: rawMarkdown, toLane: lane)
                return (creation.source, ())
            }
        }

        /// Toggle sidebar visibility.
        public func toggleSidebar() {
            isSidebarVisible.toggle()
        }

        /// Toggle the comment sidebar's visibility.
        public func toggleCommentSidebar() {
            isCommentSidebarVisible.toggle()
        }

        /// Toggle the document minimap (it swaps in for the marker track).
        public func toggleMinimap() {
            isMinimapVisible.toggle()
        }

        private func updateAutobahnProjection(
            for url: URL,
            content: String,
            autoSelectBoard: Bool,
            probeServer: Bool
        ) {
            let configuration = AutobahnConfiguration.load(forBacklogURL: url)
            let board = AutobahnBoardDocument(source: content, configuration: configuration)
            let available = fileKind == .markdown
                && configuration.matchesBacklogFile(url)
                && board.isValid

            autobahnConfiguration = configuration
            isAutobahnBoardAvailable = available

            if !available {
                isAutobahnServerRunning = false
                if viewMode == .board { viewMode = .previewOnly }
                return
            }
            if autoSelectBoard { viewMode = .board }
            guard probeServer else { return }

            isAutobahnServerRunning = false
            let generation = loadGeneration
            autobahnProbeTask = Task { [weak self] in
                let running = await AutobahnServerDetector.isRunning(
                    configuration: configuration,
                    backlogURL: url
                )
                guard !Task.isCancelled,
                      let self,
                      loadGeneration == generation,
                      currentFileURL == url
                else {
                    return
                }
                isAutobahnServerRunning = running
            }
        }

        private func applyAutobahnEdit<Value>(
            _ edit: (AutobahnBoardDocument) throws -> (String, Value)
        ) throws -> Value {
            let disk = try readAutobahnFromDisk()
            let (updated, value) = try edit(disk.board)

            fileWatcher.pauseForSave()
            defer { fileWatcher.resumeAfterSave() }
            try updated.write(to: disk.url, atomically: true, encoding: .utf8)
            markdownContent = updated
            lastSavedContent = updated
            updateAutobahnProjection(
                for: disk.url,
                content: updated,
                autoSelectBoard: false,
                probeServer: false
            )
            return value
        }

        private struct AutobahnDiskDocument {
            let url: URL
            let content: String
            let board: AutobahnBoardDocument
        }

        private func readAutobahnFromDisk() throws -> AutobahnDiskDocument {
            guard let url = currentFileURL else { throw AutobahnBoardError.invalidBoard }
            guard !hasUnsavedChanges else { throw AutobahnBoardError.unsavedChanges }

            let configuration = AutobahnConfiguration.load(forBacklogURL: url)
            guard configuration.matchesBacklogFile(url) else {
                throw AutobahnBoardError.invalidBoard
            }
            let content = try String(contentsOf: url, encoding: .utf8)
            let board = AutobahnBoardDocument(source: content, configuration: configuration)
            guard board.isValid else { throw AutobahnBoardError.invalidBoard }
            return AutobahnDiskDocument(url: url, content: content, board: board)
        }

        private func adoptAutobahnDiskContent(_ disk: AutobahnDiskDocument) {
            markdownContent = disk.content
            lastSavedContent = disk.content
            fileWatcher.acknowledge()
            updateAutobahnProjection(
                for: disk.url,
                content: disk.content,
                autoSelectBoard: false,
                probeServer: false
            )
        }
    }
#endif
