#if os(macOS)
    import AppKit
    import SwiftUI

    /// A quiet, document-native projection of an Autobahn backlog.
    struct AutobahnBoardView: View {
        @Environment(DocumentState.self) private var documentState
        @Environment(AppSettings.self) private var appSettings
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        @State private var selectedCardID: String?
        @State private var editor: EditorSession?
        @State private var operationError: String?
        @State private var keyMonitor: Any?
        @State private var dropTargets: [AutobahnDropTarget] = []
        @State private var cardDrag: CardDrag?
        @State private var pinnedDropTargets: [AutobahnPinnedDropTarget] = []
        @State private var pinnedDrag: PinnedDrag?

        private enum EditorTarget {
            case card(id: String)
            case newCard(id: String, lane: String)
            case pin(index: Int)
            case newPin

            var isNewCard: Bool {
                if case .newCard = self { true } else { false }
            }
        }

        private struct EditorSession {
            let target: EditorTarget
            var title: String
            var originalMarkdown: String
            var draftMarkdown: String
            var hasConflict = false

            var reference: String {
                switch target {
                case let .card(id), let .newCard(id, _): id
                case .newPin: "New pin"
                case .pin: "Pinned"
                }
            }

            var conflictSubject: String {
                switch target {
                case .pin, .newPin: "pinned card"
                case .card, .newCard: "card"
                }
            }
        }

        private struct CardDrag {
            let id: String
            let location: CGPoint
            let grabOffset: CGSize?
            let placement: AutobahnDropPlacement?
        }

        private struct PinnedDrag {
            let index: Int
            let location: CGPoint
            let grabOffset: CGSize?
            let placement: AutobahnPinnedDropPlacement?
        }

        private var board: AutobahnBoardDocument {
            AutobahnBoardDocument(
                source: documentState.markdownContent,
                configuration: documentState.autobahnConfiguration
            )
        }

        private var selectedCard: AutobahnCard? {
            guard let selectedCardID else { return nil }
            return board.cards.first { $0.id == selectedCardID }
        }

        private var editorDraft: Binding<String> {
            Binding(
                get: { editor?.draftMarkdown ?? "" },
                set: { editor?.draftMarkdown = $0 }
            )
        }

        private var colors: ThemeColors {
            appSettings.theme.colors
        }

        private var boardColorScheme: ColorScheme {
            switch appSettings.theme {
            case .solarizedDark: .dark
            case .solarizedLight: .light
            }
        }

        private var motion: MotionPreference {
            MotionPreference(reduceMotion: reduceMotion)
        }

        private var cardModeTransition: AnyTransition {
            guard !reduceMotion else { return .opacity }
            return .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 8)),
                removal: .opacity.combined(with: .offset(y: -4))
            )
        }

        var body: some View {
            ZStack {
                boardSurface

                if editor != nil || selectedCard != nil {
                    detailOverlay
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                        .zIndex(10)
                }
            }
            .background(colors.background)
            .environment(\.colorScheme, boardColorScheme)
            .animation(reduceMotion ? nil : AnimationConstants.quickShift, value: selectedCardID)
            .onAppear {
                installKeyMonitor()
                reloadExternalBoardChangeIfNeeded()
            }
            .onDisappear(perform: removeKeyMonitor)
            .onChange(of: documentState.markdownContent) {
                if editor == nil, selectedCardID != nil, selectedCard == nil {
                    selectedCardID = nil
                }
            }
            .onChange(of: documentState.isFileOutdated) { _, isOutdated in
                if isOutdated { reloadExternalBoardChangeIfNeeded() }
            }
        }

        private var boardSurface: some View {
            VStack(spacing: 0) {
                boardHeader

                if let operationError {
                    Text(operationError)
                        .font(.caption)
                        .foregroundStyle(colors.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 28)
                        .padding(.top, 10)
                }

                GeometryReader { proxy in
                    let availableWidth = max(proxy.size.width - 56, 0)
                    let laneWidth = max((availableWidth - 3) / 4, 230)
                    ScrollView([.horizontal, .vertical]) {
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(Array(board.lanes.enumerated()), id: \.offset) { index, lane in
                                AutobahnLaneView(
                                    lane: lane,
                                    width: laneWidth,
                                    showsLeadingRule: index > 0,
                                    theme: appSettings.theme,
                                    onOpen: openCard,
                                    draggedCardID: cardDrag?.id,
                                    dropPlacement: cardDrag?.placement,
                                    onDragChanged: updateCardDrag,
                                    onDragEnded: finishCardDrag
                                )
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.top, 22)
                        .padding(.bottom, 48)
                        .frame(
                            minWidth: proxy.size.width,
                            minHeight: proxy.size.height,
                            alignment: .topLeading
                        )
                    }
                    .scrollIndicators(.automatic)
                }
            }
            .coordinateSpace(name: AutobahnBoardCoordinateSpace.name)
            .onPreferenceChange(AutobahnDropTargetPreferenceKey.self) {
                dropTargets = $0
            }
            .onPreferenceChange(AutobahnPinnedDropTargetPreferenceKey.self) {
                pinnedDropTargets = $0
            }
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    cardDragGhost
                    pinnedCardDragGhost
                }
            }
        }

        @ViewBuilder
        private var cardDragGhost: some View {
            if let cardDrag,
               let card = board.cards.first(where: { $0.id == cardDrag.id }),
               let source = dropTargets.first(where: { $0.cardID == cardDrag.id }),
               let grabOffset = cardDrag.grabOffset
            {
                AutobahnCardDragGhost(card: card, theme: appSettings.theme)
                    .frame(width: source.frame.width, height: source.frame.height)
                    .offset(
                        x: cardDrag.location.x - grabOffset.width,
                        y: cardDrag.location.y - grabOffset.height
                    )
                    .allowsHitTesting(false)
                    .zIndex(20)
            }
        }

        @ViewBuilder
        private var pinnedCardDragGhost: some View {
            if let pinnedDrag,
               board.pinnedNotes.indices.contains(pinnedDrag.index),
               let source = pinnedDropTargets.first(where: {
                   $0.index == pinnedDrag.index
               }),
               let grabOffset = pinnedDrag.grabOffset
            {
                AutobahnPinnedCardFace(
                    note: board.pinnedNotes[pinnedDrag.index],
                    style: source.style,
                    theme: appSettings.theme
                )
                .frame(width: source.frame.width, height: source.frame.height)
                .offset(
                    x: pinnedDrag.location.x - grabOffset.width,
                    y: pinnedDrag.location.y - grabOffset.height
                )
                .allowsHitTesting(false)
                .zIndex(21)
            }
        }

        private var boardHeader: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    Spacer(minLength: 16)

                    HStack(spacing: 7) {
                        Circle()
                            .fill(documentState.isAutobahnServerRunning
                                ? colors.accent : colors.foregroundSecondary.opacity(0.45))
                            .frame(width: 5, height: 5)
                        Text(documentState.isAutobahnServerRunning
                            ? "Server running" : "Local Markdown")
                            .font(.caption)
                            .foregroundStyle(colors.foregroundSecondary)
                    }

                    Text("P for new pin")
                        .font(.caption)
                        .foregroundStyle(colors.foregroundSecondary)
                        .accessibilityLabel("Press P to create a pinned card")
                        .help("Create a pinned card")

                    Text("N for new card")
                        .font(.caption)
                        .foregroundStyle(colors.foregroundSecondary)
                        .accessibilityLabel("Press N to create a card")
                        .help("Create a card in \(defaultCreationLane)")
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 11)

                if let banner = board.pinnedNotes.first {
                    AutobahnPinnedCard(
                        note: banner,
                        index: 0,
                        style: .banner,
                        theme: appSettings.theme,
                        isBeingDragged: pinnedDrag?.index == 0,
                        dropEdge: pinnedDrag?.placement?.targetIndex == 0
                            ? pinnedDrag?.placement?.edge : nil,
                        onOpen: { beginEditingPinnedNote(at: 0) },
                        onDragChanged: updatePinnedNoteDrag,
                        onDragEnded: finishPinnedNoteDrag
                    )
                    .padding(.horizontal, 28)
                    .padding(.bottom, board.pinnedNotes.count > 1 ? 10 : 14)

                    if board.pinnedNotes.count > 1 {
                        ScrollView(.horizontal) {
                            HStack(spacing: 10) {
                                ForEach(
                                    Array(board.pinnedNotes.enumerated().dropFirst()),
                                    id: \.offset
                                ) { index, pinned in
                                    AutobahnPinnedCard(
                                        note: pinned,
                                        index: index,
                                        style: .card,
                                        theme: appSettings.theme,
                                        isBeingDragged: pinnedDrag?.index == index,
                                        dropEdge: pinnedDrag?.placement?.targetIndex == index
                                            ? pinnedDrag?.placement?.edge : nil,
                                        onOpen: { beginEditingPinnedNote(at: index) },
                                        onDragChanged: updatePinnedNoteDrag,
                                        onDragEnded: finishPinnedNoteDrag
                                    )
                                    .frame(width: 220)
                                }
                            }
                            .padding(.horizontal, 28)
                            .padding(.bottom, 14)
                        }
                        .scrollIndicators(.hidden)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(colors.border.opacity(0.45)).frame(height: 1)
            }
        }

        private var detailOverlay: some View {
            ZStack {
                colors.background.opacity(0.82)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: closeDetail)

                ZStack {
                    if let editor {
                        AutobahnMarkdownEditor(
                            reference: editor.reference,
                            title: editor.title,
                            conflictSubject: editor.conflictSubject,
                            draft: editorDraft,
                            errorMessage: operationError,
                            hasConflict: editor.hasConflict,
                            theme: appSettings.theme,
                            onSave: saveEditor,
                            onCancel: cancelEditor,
                            onReload: reloadEditor,
                            onWriteAnyway: writeEditorAnyway
                        )
                        .transition(cardModeTransition)
                        .zIndex(2)
                    } else if let selectedCard {
                        AutobahnCardDetail(
                            card: selectedCard,
                            rawMarkdown: board.rawMarkdown(forCardID: selectedCard.id)
                                ?? selectedCard.markdownBody,
                            theme: appSettings.theme
                        )
                        .transition(cardModeTransition)
                    }
                }
                .frame(maxWidth: 660, maxHeight: 720)
                .padding(36)
                .animation(motion.resolved(.crossfade), value: editor != nil)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }

        private var defaultCreationLane: String {
            board.configuration.lanes.dropFirst().first
                ?? board.configuration.lanes.first
                ?? "Next"
        }

        private func openCard(_ card: AutobahnCard) {
            operationError = nil
            selectedCardID = card.id
        }

        private func beginEditingPinnedNote(at index: Int) {
            guard board.pinnedNotes.indices.contains(index) else { return }
            let pinned = board.pinnedNotes[index]
            operationError = nil
            selectedCardID = nil
            editor = EditorSession(
                target: .pin(index: index),
                title: pinned.title,
                originalMarkdown: pinned.markdown,
                draftMarkdown: pinned.markdown
            )
        }

        private func beginNewPinnedNote() {
            operationError = nil
            selectedCardID = nil
            let draft = board.newPinnedNoteMarkdown()
            editor = EditorSession(
                target: .newPin,
                title: "New pinned card",
                originalMarkdown: "",
                draftMarkdown: draft
            )
        }

        private func beginEditing(_ card: AutobahnCard) {
            guard let raw = board.rawMarkdown(forCardID: card.id) else { return }
            operationError = nil
            selectedCardID = card.id
            editor = EditorSession(
                target: .card(id: card.id),
                title: card.title,
                originalMarkdown: raw,
                draftMarkdown: raw
            )
        }

        private func beginEditingSelectedCard() {
            guard editor == nil, let selectedCard else { return }
            beginEditing(selectedCard)
        }

        private func beginNewCard() {
            do {
                let lane = defaultCreationLane
                let creation = try board.addingCard(toLane: lane)
                let projected = AutobahnBoardDocument(
                    source: creation.source,
                    configuration: board.configuration
                )
                guard let raw = projected.rawMarkdown(forCardID: creation.id) else { return }
                operationError = nil
                selectedCardID = creation.id
                editor = EditorSession(
                    target: .newCard(id: creation.id, lane: lane),
                    title: "New card",
                    originalMarkdown: "",
                    draftMarkdown: raw
                )
            } catch {
                operationError = error.localizedDescription
            }
        }

        private func saveEditor() {
            guard let editor else { return }
            do {
                switch editor.target {
                case let .newCard(_, lane):
                    try documentState.addAutobahnCard(
                        rawMarkdown: editor.draftMarkdown,
                        toLane: lane
                    )
                case let .card(id):
                    try documentState.updateAutobahnCard(
                        id: id,
                        rawMarkdown: editor.draftMarkdown,
                        expectedRawMarkdown: editor.originalMarkdown
                    )
                case .newPin:
                    try documentState.addAutobahnPinnedNote(rawMarkdown: editor.draftMarkdown)
                case let .pin(index):
                    try documentState.updateAutobahnPinnedNote(
                        at: index,
                        rawMarkdown: editor.draftMarkdown,
                        expectedRawMarkdown: editor.originalMarkdown
                    )
                }
                operationError = nil
                self.editor = nil
            } catch AutobahnBoardError.cardChangedExternally,
                AutobahnBoardError.pinnedNoteChangedExternally
            {
                operationError = nil
                self.editor?.hasConflict = true
            } catch {
                operationError = error.localizedDescription
            }
        }

        private func reloadEditor() {
            guard let editor else { return }
            do {
                let latest: String
                switch editor.target {
                case let .card(id):
                    latest = try documentState.reloadAutobahnCardMarkdown(id: id)
                case let .pin(index):
                    latest = try documentState.reloadAutobahnPinnedNoteMarkdown(at: index)
                case .newCard, .newPin:
                    return
                }
                self.editor?.originalMarkdown = latest
                self.editor?.draftMarkdown = latest
                self.editor?.hasConflict = false
                operationError = nil
            } catch {
                operationError = error.localizedDescription
            }
        }

        private func writeEditorAnyway() {
            guard let editor else { return }
            do {
                switch editor.target {
                case let .card(id):
                    try documentState.updateAutobahnCard(
                        id: id,
                        rawMarkdown: editor.draftMarkdown,
                        expectedRawMarkdown: editor.originalMarkdown,
                        allowOverwriteIfChanged: true
                    )
                case let .pin(index):
                    try documentState.updateAutobahnPinnedNote(
                        at: index,
                        rawMarkdown: editor.draftMarkdown,
                        expectedRawMarkdown: editor.originalMarkdown,
                        allowOverwriteIfChanged: true
                    )
                case .newCard, .newPin:
                    return
                }
                operationError = nil
                self.editor = nil
            } catch {
                operationError = error.localizedDescription
            }
        }

        private func cancelEditor() {
            if editor?.target.isNewCard == true { selectedCardID = nil }
            operationError = nil
            editor = nil
        }

        private func moveCard(_ id: String, _ lane: String, _ beforeCardID: String?) {
            guard id != beforeCardID else { return }
            do {
                try documentState.moveAutobahnCard(
                    id: id,
                    toLane: lane,
                    beforeCardID: beforeCardID
                )
                operationError = nil
            } catch {
                operationError = error.localizedDescription
            }
        }

        private func updateCardDrag(_ id: String, _ location: CGPoint) {
            let existingOffset = cardDrag?.id == id ? cardDrag?.grabOffset : nil
            let grabOffset = existingOffset
                ?? dropTargets.first(where: { $0.cardID == id }).map { source in
                    CGSize(
                        width: location.x - source.frame.minX,
                        height: location.y - source.frame.minY
                    )
                }
            cardDrag = CardDrag(
                id: id,
                location: location,
                grabOffset: grabOffset,
                placement: resolvedDropPlacement(at: location)
            )
        }

        private func finishCardDrag(_ id: String, _ location: CGPoint) {
            let placement = resolvedDropPlacement(at: location)
            cardDrag = nil
            guard let placement else { return }
            moveCard(id, placement.lane, placement.beforeCardID)
        }

        private func resolvedDropPlacement(at location: CGPoint) -> AutobahnDropPlacement? {
            dropTargets
                .first(where: { $0.frame.contains(location) })?
                .placement(at: location)
        }

        private func updatePinnedNoteDrag(_ index: Int, _ location: CGPoint) {
            let existingOffset = pinnedDrag?.index == index ? pinnedDrag?.grabOffset : nil
            let grabOffset = existingOffset
                ?? pinnedDropTargets.first(where: { $0.index == index }).map { source in
                    CGSize(
                        width: location.x - source.frame.minX,
                        height: location.y - source.frame.minY
                    )
                }
            pinnedDrag = PinnedDrag(
                index: index,
                location: location,
                grabOffset: grabOffset,
                placement: resolvedPinnedDropPlacement(at: location)
            )
        }

        private func finishPinnedNoteDrag(_ sourceIndex: Int, _ location: CGPoint) {
            let placement = resolvedPinnedDropPlacement(at: location)
            pinnedDrag = nil
            guard let placement else { return }

            var destinationIndex = placement.insertionIndex
            if sourceIndex < destinationIndex {
                destinationIndex -= 1
            }
            destinationIndex = min(max(destinationIndex, 0), board.pinnedNotes.count - 1)
            guard sourceIndex != destinationIndex,
                  board.pinnedNotes.indices.contains(sourceIndex)
            else { return }
            let expectedRawMarkdown = board.pinnedNotes[sourceIndex].markdown

            do {
                try documentState.moveAutobahnPinnedNote(
                    from: sourceIndex,
                    to: destinationIndex,
                    expectedRawMarkdown: expectedRawMarkdown
                )
                operationError = nil
            } catch {
                operationError = error.localizedDescription
            }
        }

        private func resolvedPinnedDropPlacement(
            at location: CGPoint
        ) -> AutobahnPinnedDropPlacement? {
            pinnedDropTargets
                .first(where: { $0.frame.contains(location) })?
                .placement(at: location)
        }

        private func handleEscape() {
            if editor != nil {
                cancelEditor()
            } else {
                closeDetail()
            }
        }

        private func reloadExternalBoardChangeIfNeeded() {
            guard documentState.isFileOutdated else { return }
            do {
                _ = try documentState.reloadAutobahnBoardFromDiskIfSafe()
            } catch {
                operationError = error.localizedDescription
            }
        }

        private func installKeyMonitor() {
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.window == nil || event.window === NSApp.keyWindow else { return event }
                if event.keyCode == 53 {
                    if MkdnCommands.findTextView()?.commentOverlay != nil { return event }
                    handleEscape()
                    return nil
                }
                let blockedModifiers: NSEvent.ModifierFlags = [.command, .control, .option]
                let isTyping = (NSApp.keyWindow?.firstResponder as? NSTextView)?.isEditable == true
                guard event.modifierFlags.intersection(blockedModifiers).isEmpty,
                      !isTyping,
                      editor == nil,
                      let key = event.charactersIgnoringModifiers?.lowercased()
                else {
                    return event
                }
                switch key {
                case "e" where selectedCard != nil:
                    beginEditingSelectedCard()
                    return nil
                case "p" where selectedCard == nil:
                    beginNewPinnedNote()
                    return nil
                case "n" where selectedCard == nil:
                    beginNewCard()
                    return nil
                default:
                    return event
                }
            }
        }

        private func removeKeyMonitor() {
            guard let keyMonitor else { return }
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }

        private func closeDetail() {
            guard editor == nil else { return }
            operationError = nil
            selectedCardID = nil
        }
    }

#endif
