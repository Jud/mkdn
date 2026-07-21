#if os(macOS)
    import SwiftUI
    import UniformTypeIdentifiers

    /// Root content view that switches between preview-only and side-by-side modes.
    /// Overlays a unified stateful orb indicator and an ephemeral mode label.
    /// Bridges the system `colorScheme` environment to `AppSettings` for auto-theming.
    public struct ContentView: View {
        @Environment(DocumentState.self) private var documentState
        @Environment(AppSettings.self) private var appSettings
        @Environment(FindState.self) private var findState
        @Environment(OutlineState.self) private var outlineState
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        @State private var loadingOrbPulsing = false
        @State private var loadingOrbHaloExpanded = false

        private var motion: MotionPreference {
            MotionPreference(reduceMotion: reduceMotion)
        }

        public init() {}

        public var body: some View {
            ZStack {
                Group {
                    if documentState.currentFileURL == nil {
                        WelcomeView()
                    } else {
                        switch documentState.fileKind {
                        case .sourceCode, .plainText:
                            CodeFileView()
                                .transition(.opacity)
                        case .markdown:
                            switch documentState.viewMode {
                            case .previewOnly:
                                MarkdownPreviewView()
                                    .transition(.opacity)
                            case .sideBySide:
                                SplitEditorView()
                                    .transition(.move(edge: .leading).combined(with: .opacity))
                            case .board:
                                AutobahnBoardView()
                                    .transition(.opacity)
                            }
                        }
                    }
                }
                .animation(motion.resolved(.gentleSpring), value: documentState.viewMode)

                if documentState.isLoadingGateActive {
                    loadingGateOrb
                        .transition(.opacity)
                }

                TheOrbView()

                FindBarView()
                    .allowsHitTesting(findState.isVisible)
                    .accessibilityHidden(!findState.isVisible)

                OutlineNavigatorView()
                    .allowsHitTesting(outlineState.isHUDVisible || outlineState.isBreadcrumbVisible)
                    .accessibilityHidden(!outlineState.isBreadcrumbVisible && !outlineState.isHUDVisible)
                    .zIndex(outlineState.isHUDVisible ? 1 : 0)
            }
            .animation(motion.resolved(.fadeOut), value: documentState.isLoadingGateActive)
            .frame(minWidth: 600, minHeight: 400)
            .background(appSettings.theme.colors.background)
            .background(WindowAccessor())
            .onAppear {
                appSettings.systemColorScheme = colorScheme
            }
            .onChange(of: colorScheme) { _, newScheme in
                let themeAnimation = reduceMotion
                    ? AnimationConstants.reducedCrossfade
                    : AnimationConstants.crossfade
                withAnimation(themeAnimation) {
                    appSettings.systemColorScheme = newScheme
                }
            }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                handleFileDrop(providers)
            }
        }

        private var loadingGateOrb: some View {
            OrbVisual(
                color: AnimationConstants.orbLoadingColor,
                isPulsing: loadingOrbPulsing,
                isHaloExpanded: loadingOrbHaloExpanded
            )
            .onAppear {
                if motion.allowsContinuousAnimation {
                    withAnimation(motion.resolved(.breathe)) { loadingOrbPulsing = true }
                    withAnimation(motion.resolved(.haloBloom)) { loadingOrbHaloExpanded = true }
                } else {
                    loadingOrbPulsing = true
                    loadingOrbHaloExpanded = true
                }
            }
            .onDisappear {
                loadingOrbPulsing = false
                loadingOrbHaloExpanded = false
            }
        }

        private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isTextFile else {
                    return
                }
                Task { @MainActor in
                    try? documentState.loadFile(at: url)
                }
            }
            return true
        }
    }
#endif
