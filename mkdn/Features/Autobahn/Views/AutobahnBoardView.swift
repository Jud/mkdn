#if os(macOS)
    import SwiftUI

    /// A quiet, document-native projection of an Autobahn backlog.
    struct AutobahnBoardView: View {
        @Environment(DocumentState.self) private var documentState
        @Environment(AppSettings.self) private var appSettings
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        @State private var selectedCardID: String?
        @State private var isEditing = false
        @State private var isCreating = false
        @State private var creationLane: String?
        @State private var originalMarkdown = ""
        @State private var draftMarkdown = ""
        @State private var operationError: String?
        @State private var hasEditConflict = false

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

        private var colors: ThemeColors {
            appSettings.theme.colors
        }

        private var boardColorScheme: ColorScheme {
            switch appSettings.theme {
            case .solarizedDark: .dark
            case .solarizedLight: .light
            }
        }

        var body: some View {
            ZStack {
                boardSurface

                if isEditing || selectedCard != nil {
                    detailOverlay
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                        .zIndex(10)
                }
            }
            .background(colors.background)
            .environment(\.colorScheme, boardColorScheme)
            .animation(reduceMotion ? nil : AnimationConstants.quickShift, value: selectedCardID)
            .onExitCommand(perform: handleEscape)
            .onChange(of: documentState.markdownContent) {
                if !isEditing, selectedCardID != nil, selectedCard == nil {
                    selectedCardID = nil
                }
            }
        }

        private var boardSurface: some View {
            VStack(spacing: 0) {
                boardHeader

                if let note = board.pinnedNotes.first {
                    pinnedNote(note)
                }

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
                                    onMove: moveCard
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
        }

        private var boardHeader: some View {
            HStack(spacing: 14) {
                Circle()
                    .fill(colors.accent)
                    .frame(width: 9, height: 9)
                    .shadow(color: colors.accent.opacity(0.18), radius: 0, x: 0, y: 0)
                    .overlay(Circle().stroke(colors.accent.opacity(0.12), lineWidth: 6))

                VStack(alignment: .leading, spacing: 2) {
                    Text(documentState.currentFileURL?.lastPathComponent ?? "Backlog")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(colors.foreground)
                    Text(documentState.currentFileURL?.deletingLastPathComponent().path ?? "")
                        .font(.system(size: 11))
                        .foregroundStyle(colors.foregroundSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 20)

                HStack(spacing: 7) {
                    Circle()
                        .fill(documentState.isAutobahnServerRunning
                            ? colors.accent : colors.foregroundSecondary.opacity(0.45))
                        .frame(width: 5, height: 5)
                    Text(documentState.isAutobahnServerRunning
                        ? "Autobahn connected" : "Markdown-backed")
                        .font(.caption)
                        .foregroundStyle(colors.foregroundSecondary)
                }

                Button(action: beginNewCard) {
                    Label("New Card", systemImage: "plus")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Create a card in \(defaultCreationLane)")
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
        }

        private func pinnedNote(_ note: AutobahnPinnedNote) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(note.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(colors.foreground)
                Text(note.summary)
                    .font(.system(size: 12))
                    .foregroundStyle(colors.foregroundSecondary)
                    .lineLimit(2)
                Spacer(minLength: 12)
                if board.pinnedNotes.count > 1 {
                    Text("+\(board.pinnedNotes.count - 1) notes")
                        .font(.caption2)
                        .foregroundStyle(colors.foregroundSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 13)
            .overlay(alignment: .top) {
                Rectangle().fill(colors.border.opacity(0.45)).frame(height: 1)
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

                Group {
                    if isEditing {
                        AutobahnCardEditor(
                            cardID: selectedCardID ?? "New card",
                            draft: $draftMarkdown,
                            errorMessage: operationError,
                            hasConflict: hasEditConflict,
                            theme: appSettings.theme,
                            onSave: saveFocusedEdit,
                            onCancel: cancelFocusedEdit,
                            onReload: reloadFocusedEdit,
                            onWriteAnyway: writeFocusedEditAnyway
                        )
                    } else if let selectedCard {
                        AutobahnCardDetail(
                            card: selectedCard,
                            theme: appSettings.theme,
                            scaleFactor: appSettings.scaleFactor,
                            baseURL: documentState.currentFileURL?.deletingLastPathComponent(),
                            onEdit: { beginEditing(selectedCard) },
                            onClose: closeDetail
                        )
                    }
                }
                .frame(maxWidth: 660, maxHeight: 720)
                .padding(36)
            }
        }

        private var defaultCreationLane: String {
            board.configuration.lanes.dropFirst().first
                ?? board.configuration.lanes.first
                ?? "Next"
        }

        private func openCard(_ card: AutobahnCard) {
            operationError = nil
            hasEditConflict = false
            selectedCardID = card.id
        }

        private func beginEditing(_ card: AutobahnCard) {
            guard let raw = board.rawMarkdown(forCardID: card.id) else { return }
            operationError = nil
            hasEditConflict = false
            selectedCardID = card.id
            originalMarkdown = raw
            draftMarkdown = raw
            isCreating = false
            creationLane = nil
            isEditing = true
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
                hasEditConflict = false
                selectedCardID = creation.id
                originalMarkdown = ""
                draftMarkdown = raw
                isCreating = true
                creationLane = lane
                isEditing = true
            } catch {
                operationError = error.localizedDescription
            }
        }

        private func saveFocusedEdit() {
            guard let selectedCardID else { return }
            do {
                if isCreating, let creationLane {
                    _ = try documentState.addAutobahnCard(
                        rawMarkdown: draftMarkdown,
                        toLane: creationLane
                    )
                } else {
                    try documentState.updateAutobahnCard(
                        id: selectedCardID,
                        rawMarkdown: draftMarkdown,
                        expectedRawMarkdown: originalMarkdown
                    )
                }
                operationError = nil
                hasEditConflict = false
                isEditing = false
                isCreating = false
                creationLane = nil
            } catch AutobahnBoardError.cardChangedExternally {
                operationError = nil
                hasEditConflict = true
            } catch {
                operationError = error.localizedDescription
            }
        }

        private func reloadFocusedEdit() {
            guard let selectedCardID else { return }
            do {
                let latest = try documentState.reloadAutobahnCardMarkdown(id: selectedCardID)
                originalMarkdown = latest
                draftMarkdown = latest
                operationError = nil
                hasEditConflict = false
            } catch {
                operationError = error.localizedDescription
            }
        }

        private func writeFocusedEditAnyway() {
            guard let selectedCardID else { return }
            do {
                try documentState.updateAutobahnCard(
                    id: selectedCardID,
                    rawMarkdown: draftMarkdown,
                    expectedRawMarkdown: originalMarkdown,
                    allowOverwriteIfChanged: true
                )
                operationError = nil
                hasEditConflict = false
                isEditing = false
            } catch {
                operationError = error.localizedDescription
            }
        }

        private func cancelFocusedEdit() {
            operationError = nil
            hasEditConflict = false
            isEditing = false
            if isCreating { selectedCardID = nil }
            isCreating = false
            creationLane = nil
        }

        private func moveCard(_ id: String, _ lane: String, _ beforeCardID: String?) -> Bool {
            guard id != beforeCardID else { return false }
            do {
                try documentState.moveAutobahnCard(
                    id: id,
                    toLane: lane,
                    beforeCardID: beforeCardID
                )
                operationError = nil
                return true
            } catch {
                operationError = error.localizedDescription
                return false
            }
        }

        private func handleEscape() {
            if isEditing { cancelFocusedEdit() } else { closeDetail() }
        }

        private func closeDetail() {
            guard !isEditing else { return }
            operationError = nil
            selectedCardID = nil
        }
    }

    private struct AutobahnLaneView: View {
        let lane: AutobahnLane
        let width: CGFloat
        let showsLeadingRule: Bool
        let theme: AppTheme
        let onOpen: (AutobahnCard) -> Void
        let onMove: (String, String, String?) -> Bool

        @State private var isDropTargeted = false

        private var isShipped: Bool {
            lane.name.caseInsensitiveCompare("Shipped") == .orderedSame
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(lane.name)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("\(lane.cards.count)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(theme.colors.foregroundSecondary)
                }
                .foregroundStyle(theme.colors.foreground)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)

                ForEach(lane.cards) { card in
                    AutobahnCardDropRow(
                        card: card,
                        laneName: lane.name,
                        theme: theme,
                        onOpen: onOpen,
                        onMove: onMove
                    )
                }

                if !isShipped {
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .contentShape(Rectangle())
                        .background(theme.colors.accent.opacity(isDropTargeted ? 0.05 : 0))
                        .dropDestination(for: String.self) { items, _ in
                            guard let id = items.first else { return false }
                            return onMove(id, lane.name, nil)
                        } isTargeted: { isDropTargeted = $0 }
                }
            }
            .frame(width: width, alignment: .top)
            .padding(.horizontal, 4)
            .opacity(isShipped ? 0.58 : 1)
            .overlay(alignment: .leading) {
                if showsLeadingRule {
                    Rectangle()
                        .fill(theme.colors.border.opacity(0.42))
                        .frame(width: 1)
                }
            }
        }
    }

    private struct AutobahnCardDropRow: View {
        let card: AutobahnCard
        let laneName: String
        let theme: AppTheme
        let onOpen: (AutobahnCard) -> Void
        let onMove: (String, String, String?) -> Bool

        @State private var isHovered = false
        @State private var isDropTargeted = false

        var body: some View {
            Group {
                if card.isDone {
                    rowButton
                } else {
                    rowButton.draggable(card.id)
                }
            }
            .dropDestination(for: String.self) { items, _ in
                guard !card.isDone, let id = items.first, id != card.id else { return false }
                return onMove(id, laneName, card.id)
            } isTargeted: { isDropTargeted = $0 }
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(isDropTargeted ? theme.colors.accent : theme.colors.border.opacity(0.42))
                    .frame(height: isDropTargeted ? 2 : 1)
            }
            .onHover { isHovered = $0 }
        }

        private var rowButton: some View {
            Button { onOpen(card) } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(card.id)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(theme.colors.foregroundSecondary)
                        Spacer(minLength: 4)
                        if let size = card.size, !size.isEmpty {
                            Text(size)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(theme.colors.foregroundSecondary)
                                .lineLimit(1)
                        }
                    }

                    Text(card.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(theme.colors.foreground)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if !card.summary.isEmpty {
                        Text(card.summary)
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.colors.foregroundSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    if let status = card.status, !status.isEmpty {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(card.isBlocked
                                    ? theme.colors.danger : theme.colors.accent.opacity(0.8))
                                .frame(width: 5, height: 5)
                            Text(status)
                                .font(.system(size: 10.5))
                                .foregroundStyle(theme.colors.foregroundSecondary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
                .background(theme.colors.foreground.opacity(isHovered ? 0.035 : 0))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(card.isDone
                ? "Opens the shipped card" : "Opens the card; drag to reorder")
        }
    }

    private struct AutobahnCardDetail: View {
        let card: AutobahnCard
        let theme: AppTheme
        let scaleFactor: CGFloat
        let baseURL: URL?
        let onEdit: () -> Void
        let onClose: () -> Void

        var body: some View {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 9) {
                            Text(card.id)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(theme.colors.foregroundSecondary)
                            Text(card.isDone ? "Shipped · filed in \(card.sourceLane)" : card.lane)
                                .font(.caption)
                                .foregroundStyle(theme.colors.foregroundSecondary)
                        }
                        Text(card.title)
                            .font(.system(size: 23, weight: .semibold))
                            .foregroundStyle(theme.colors.foreground)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 16)
                    Button("Edit", action: onEdit)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .keyboardShortcut("e", modifiers: [])
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.colors.foregroundSecondary)
                    .help("Close")
                }
                .padding(22)

                Rectangle()
                    .fill(theme.colors.border.opacity(0.45))
                    .frame(height: 1)

                MarkdownContentView(
                    blocks: MarkdownRenderer.render(text: card.markdownBody, theme: theme),
                    theme: theme,
                    scaleFactor: scaleFactor,
                    baseURL: baseURL
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(theme.colors.backgroundSecondary)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.overlay))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.overlay)
                    .stroke(theme.colors.border.opacity(DesignTokens.Stroke.resting), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.2), radius: 28, y: 14)
        }
    }

    private struct AutobahnCardEditor: View {
        let cardID: String
        @Binding var draft: String
        let errorMessage: String?
        let hasConflict: Bool
        let theme: AppTheme
        let onSave: () -> Void
        let onCancel: () -> Void
        let onReload: () -> Void
        let onWriteAnyway: () -> Void

        @FocusState private var editorFocused: Bool

        var body: some View {
            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(cardID)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(theme.colors.foregroundSecondary)
                        Text("Edit card Markdown")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(theme.colors.foreground)
                    }
                    Spacer()
                    Button("Cancel", action: onCancel)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("Save", action: onSave)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .keyboardShortcut("s", modifiers: .command)
                }
                .padding(20)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(theme.colors.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 10)
                }

                if hasConflict {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("This card changed in another editor")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(theme.colors.foreground)
                            Text("Which version do you want to keep?")
                                .font(.caption)
                                .foregroundStyle(theme.colors.foregroundSecondary)
                        }
                        Spacer(minLength: 12)
                        Button("Use Latest", action: onReload)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("Keep My Draft", action: onWriteAnyway)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(theme.colors.warning)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                }

                Rectangle()
                    .fill(theme.colors.border.opacity(0.45))
                    .frame(height: 1)

                TextEditor(text: $draft)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(theme.colors.foreground)
                    .scrollContentBackground(.hidden)
                    .background(theme.colors.backgroundSecondary)
                    .padding(14)
                    .focused($editorFocused)
                    .focusEffectDisabled()
            }
            .background(theme.colors.backgroundSecondary)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.overlay))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.overlay)
                    .stroke(theme.colors.border.opacity(DesignTokens.Stroke.engaged), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.2), radius: 28, y: 14)
            .onAppear { editorFocused = true }
        }
    }
#endif
