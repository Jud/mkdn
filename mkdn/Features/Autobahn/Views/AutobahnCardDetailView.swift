#if os(macOS)
    import AppKit
    import SwiftUI

    struct AutobahnCardDetail: View {
        let card: AutobahnCard
        let rawMarkdown: String
        let theme: AppTheme

        var body: some View {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 9) {
                            Text(card.id)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(theme.colors.foregroundSecondary)
                            Text(card.lane)
                                .font(.caption)
                                .foregroundStyle(theme.colors.foregroundSecondary)
                        }
                        Text(card.title)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(theme.colors.foreground)
                            .fixedSize(horizontal: false, vertical: true)
                        if !card.tags.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(Array(card.tags.enumerated()), id: \.offset) { _, tag in
                                    Text(tag)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(theme.colors.foregroundSecondary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(theme.colors.foreground.opacity(0.045))
                                        .clipShape(Capsule())
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                    Spacer(minLength: 16)
                    Text("E to edit")
                        .font(.caption)
                        .foregroundStyle(theme.colors.foregroundSecondary)
                }
                .padding(22)

                Rectangle()
                    .fill(theme.colors.border.opacity(0.45))
                    .frame(height: 1)

                AutobahnMarkdownPage(
                    markdown: card.markdownBody,
                    rawMarkdown: rawMarkdown
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(theme.colors.background)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.overlay))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.overlay)
                    .stroke(theme.colors.border.opacity(DesignTokens.Stroke.resting), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.2), radius: 28, y: 14)
        }
    }

    /// The same TextKit-backed surface used by the full document viewer, with
    /// isolated navigation state so opening a card does not disturb the backlog.
    private struct AutobahnMarkdownPage: View {
        @Environment(AppSettings.self) private var appSettings
        @Environment(DocumentState.self) private var ownerDocumentState

        let markdown: String
        let rawMarkdown: String

        @State private var renderedBlocks: [IndexedBlock] = []
        @State private var textStorageResult = TextStorageResult(
            attributedString: NSAttributedString(),
            attachments: []
        )
        @State private var detailDocumentState = DocumentState()
        @State private var findState = FindState()
        @State private var outlineState = OutlineState()
        @State private var mapState = PreviewMapState()
        @State private var isLoadingGateActive = false
        @State private var anchorTape: AnchorTape?
        @State private var resolvedComments: ResolvedComments?
        @State private var commentContext: AutobahnCardCommentContext?
        @State private var commentRevision = 0

        var body: some View {
            SelectableTextView(
                attributedText: textStorageResult.attributedString,
                attachments: textStorageResult.attachments,
                blocks: renderedBlocks,
                theme: appSettings.theme,
                isFullReload: false,
                reduceMotion: true,
                appSettings: appSettings,
                documentState: detailDocumentState,
                findQuery: "",
                findCurrentIndex: 0,
                findIsVisible: false,
                findState: findState,
                outlineState: outlineState,
                headingOffsets: textStorageResult.headingOffsets,
                documentHeightModel: textStorageResult.documentHeightModel,
                resolvedComments: resolvedComments,
                anchorTape: anchorTape,
                commentStore: ownerDocumentState,
                commentSelectorTransform: { selector in
                    commentContext?.ownerSelector(for: selector)
                },
                commentRevision: commentRevision,
                mapState: mapState,
                progressiveSession: nil,
                onProgressiveOpenFinished: nil,
                isLoadingGateActive: $isLoadingGateActive
            )
            .background(appSettings.theme.colors.background)
            .task(id: markdown) { render() }
            .onChange(of: ownerDocumentState.markdownContent) { render() }
            .onChange(of: appSettings.theme) { render() }
            .onChange(of: appSettings.scaleFactor) { render() }
        }

        private func render() {
            let blocks = MarkdownRenderer.render(text: markdown, theme: appSettings.theme)
            let result = MarkdownTextStorageBuilder.build(
                blocks: blocks,
                theme: appSettings.theme,
                scaleFactor: appSettings.scaleFactor * 0.9,
                appSettings: appSettings
            )
            let localTape = AnchorTape.build(from: result.attributedString)
            let ownerDocument = CommentDocument.parse(ownerDocumentState.markdownContent)
            let ownerTape = buildTape(for: ownerDocument.body)
            let cardTape = buildTape(for: rawMarkdown)
            let context = AutobahnCardCommentContext.make(
                localTape: localTape,
                cardTape: cardTape,
                ownerTape: ownerTape,
                entries: ownerDocument.entries
            )
            detailDocumentState.markdownContent = markdown
            renderedBlocks = blocks
            textStorageResult = result
            anchorTape = localTape
            resolvedComments = context?.resolvedComments
            commentContext = context
            commentRevision &+= 1
            outlineState.updateHeadings(from: blocks)
        }

        private func buildTape(for source: String) -> AnchorTape {
            let blocks = MarkdownRenderer.render(text: source, theme: appSettings.theme)
            let result = MarkdownTextStorageBuilder.build(
                blocks: blocks,
                theme: appSettings.theme,
                scaleFactor: appSettings.scaleFactor,
                appSettings: appSettings
            )
            return AnchorTape.build(from: result.attributedString)
        }
    }

    struct AutobahnMarkdownEditor: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        let reference: String
        let title: String
        let conflictSubject: String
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
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 9) {
                            Text(reference)
                                .font(.system(size: 11, design: .monospaced))
                            Text("Editing")
                                .font(.caption)
                        }
                        .foregroundStyle(theme.colors.foregroundSecondary)
                        Text(title)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(theme.colors.foreground)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("Cancel", action: onCancel)
                        .buttonStyle(AutobahnEditorActionStyle(theme: theme, emphasis: .quiet))
                    Button(action: onSave) {
                        Text("Save")
                    }
                    .buttonStyle(AutobahnEditorActionStyle(theme: theme, emphasis: .accent))
                    .keyboardShortcut("s", modifiers: .command)
                }
                .padding(22)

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
                            Text("This \(conflictSubject) changed in another editor")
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
                    .font(.system(size: 12, design: .monospaced))
                    .lineSpacing(3)
                    .foregroundStyle(theme.colors.foreground.opacity(0.94))
                    .tint(theme.colors.accent)
                    .scrollContentBackground(.hidden)
                    .background(theme.colors.background)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .focused($editorFocused)
                    .focusEffectDisabled()
            }
            .background(theme.colors.background)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.overlay))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.overlay)
                    .stroke(theme.colors.border.opacity(DesignTokens.Stroke.engaged), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.2), radius: 28, y: 14)
            .task {
                if !reduceMotion {
                    try? await Task.sleep(for: .milliseconds(140))
                }
                guard !Task.isCancelled else { return }
                editorFocused = true
            }
        }
    }

    private struct AutobahnEditorActionStyle: ButtonStyle {
        enum Emphasis {
            case quiet
            case accent
        }

        let theme: AppTheme
        let emphasis: Emphasis

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(emphasis == .accent
                    ? theme.colors.accent : theme.colors.foregroundSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.block)
                        .fill(backgroundColor(isPressed: configuration.isPressed))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.block)
                        .stroke(borderColor, lineWidth: DesignTokens.Stroke.width)
                }
                .contentShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.block))
        }

        private var borderColor: Color {
            switch emphasis {
            case .quiet:
                theme.colors.border.opacity(DesignTokens.Stroke.resting)
            case .accent:
                theme.colors.accent.opacity(DesignTokens.Stroke.engaged)
            }
        }

        private func backgroundColor(isPressed: Bool) -> Color {
            switch emphasis {
            case .quiet:
                theme.colors.foreground.opacity(isPressed ? 0.08 : 0.025)
            case .accent:
                theme.colors.accent.opacity(isPressed ? 0.22 : 0.13)
            }
        }
    }
#endif
