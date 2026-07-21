#if os(macOS)
    import SwiftUI
    import UniformTypeIdentifiers

    /// Application menu commands.
    ///
    /// Uses `AppSettings` for theme operations and `@FocusedValue` to access
    /// the active window's `DocumentState` for document operations.
    public struct MkdnCommands: Commands {
        public let appSettings: AppSettings
        @FocusedValue(\.documentState) private var documentState
        @FocusedValue(\.findState) private var findState
        @FocusedValue(\.outlineState) private var outlineState
        @FocusedValue(\.directorySetup) private var directorySetup

        public init(appSettings: AppSettings) {
            self.appSettings = appSettings
        }

        public var body: some Commands {
            CommandGroup(replacing: .appInfo) {
                Button("About mkdn") {
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .applicationIcon: NSApp.applicationIconImage as Any,
                    ])
                }
            }

            CommandGroup(after: .appInfo) {
                Button("Set as Default Markdown App") {
                    let success = DefaultHandlerService.registerAsDefault()
                    if success {
                        documentState?.modeOverlayLabel = "Default Markdown App Set"
                    } else {
                        documentState?.modeOverlayLabel = "Could not set default — install mkdn.app first"
                    }
                }
                .disabled(!DefaultHandlerService.canRegisterAsDefault)
            }

            CommandGroup(after: .newItem) {
                Button("Close") {
                    NSApp.keyWindow?.close()
                }
                .keyboardShortcut("w", modifiers: .command)
            }

            CommandGroup(replacing: .saveItem) {
                Button("Save") {
                    try? documentState?.saveFile()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(documentState?.currentFileURL == nil || documentState?.hasUnsavedChanges != true)

                Button("Save As...") {
                    documentState?.saveAs()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(documentState == nil)
            }

            CommandGroup(after: .pasteboard) {
                Button("Find...") {
                    withAnimation(motionAnimation(.springSettle)) {
                        findState?.show()
                    }
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("Find Next") {
                    findState?.nextMatch()
                }
                .keyboardShortcut("g", modifiers: .command)

                Button("Find Previous") {
                    findState?.previousMatch()
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])

                Button("Use Selection for Find") {
                    guard let textView = Self.findTextView() else { return }
                    let range = textView.selectedRange()
                    guard range.length > 0,
                          let swiftRange = Range(range, in: textView.string)
                    else { return }
                    let selectedText = String(textView.string[swiftRange])
                    withAnimation(motionAnimation(.springSettle)) {
                        findState?.useSelection(selectedText)
                    }
                }
                .keyboardShortcut("e", modifiers: .command)
            }

            CommandGroup(replacing: .printItem) {
                Button("Page Setup...") {
                    NSApp.sendAction(
                        #selector(NSDocument.runPageLayout(_:)),
                        to: nil,
                        from: nil
                    )
                }
                .keyboardShortcut("P", modifiers: [.command, .shift])

                Button("Print...") {
                    Self.findTextView()?.printView(nil)
                }
                .keyboardShortcut("p", modifiers: .command)
            }

            CommandGroup(after: .importExport) {
                Button("Open...") {
                    openFile()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Open Directory...") {
                    openDirectory()
                }
                .keyboardShortcut("O", modifiers: [.command, .shift])

                Button("Reload") {
                    try? documentState?.reloadFile()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(documentState?.currentFileURL == nil || documentState?.isFileOutdated != true)
            }

            CommandGroup(after: .toolbar) {
                Section {
                    Button("Zoom In") {
                        appSettings.zoomIn()
                        documentState?.modeOverlayLabel = appSettings.zoomLabel
                    }
                    .keyboardShortcut("+", modifiers: .command)

                    Button("Zoom Out") {
                        appSettings.zoomOut()
                        documentState?.modeOverlayLabel = appSettings.zoomLabel
                    }
                    .keyboardShortcut("-", modifiers: .command)

                    Button("Actual Size") {
                        appSettings.zoomReset()
                        documentState?.modeOverlayLabel = appSettings.zoomLabel
                    }
                    .keyboardShortcut("0", modifiers: .command)
                }
            }

            CommandGroup(after: .sidebar) {
                Section {
                    Button("Toggle Sidebar") {
                        withAnimation(motionAnimation(.sidebarSlide)) {
                            documentState?.toggleSidebar()
                        }
                    }
                    .keyboardShortcut("l", modifiers: [.command, .shift])

                    Button("Toggle Comments") {
                        documentState?.toggleCommentSidebar()
                    }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    // Match the render gate, so the shortcut never flips an
                    // invisible flag (no document, wrong mode, non-markdown).
                    .disabled(!(documentState?.canShowCommentSidebar ?? false))

                    Button("Toggle Minimap") {
                        documentState?.toggleMinimap()
                    }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(!(documentState?.canShowMinimap ?? false))
                }

                Section {
                    Button("Preview Mode") {
                        documentState?.switchMode(to: .previewOnly)
                    }
                    .keyboardShortcut("1", modifiers: .command)

                    Button("Edit Mode") {
                        documentState?.switchMode(to: .sideBySide)
                    }
                    .keyboardShortcut("2", modifiers: .command)

                    Button("Board Mode") {
                        documentState?.switchMode(to: .board)
                    }
                    .keyboardShortcut("3", modifiers: .command)
                    .disabled(!(documentState?.isAutobahnBoardAvailable ?? false))
                }

                Section {
                    Button("Cycle Theme") {
                        appSettings.cycleTheme()
                        documentState?.modeOverlayLabel = appSettings.themeMode.displayName
                    }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                }

                Section {
                    Button("Document Outline") {
                        NotificationCenter.default.post(name: .outlineToggle, object: outlineState)
                    }
                    .keyboardShortcut("j", modifiers: .command)
                    .disabled(outlineState?.headingTree.isEmpty ?? true)
                }
            }
        }

        @MainActor
        static func findTextView() -> CodeBlockBackgroundTextView? {
            // keyWindow is the focused document in normal interactive use, but it's nil
            // when the app runs as a test-harness accessory (and can be transiently nil
            // otherwise). Fall back to the main / first visible window so the live text
            // view is still found — without this the comment-rail resize anchor silently
            // never engages off the key window.
            let windows = [NSApp.keyWindow, NSApp.mainWindow].compactMap(\.self)
                + NSApp.windows.filter(\.isVisible)
            for window in windows {
                if let content = window.contentView,
                   let textView = findTextView(in: content)
                {
                    return textView
                }
            }
            return nil
        }

        @MainActor
        static func findTextView(in view: NSView) -> CodeBlockBackgroundTextView? {
            if let textView = view as? CodeBlockBackgroundTextView {
                return textView
            }
            for subview in view.subviews {
                if let found = findTextView(in: subview) {
                    return found
                }
            }
            return nil
        }

        private func motionAnimation(_ primitive: MotionPreference.Primitive) -> Animation? {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            return MotionPreference(reduceMotion: reduceMotion).resolved(primitive)
        }

        @MainActor
        private func openDirectory() {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false

            if let fileURL = documentState?.currentFileURL {
                panel.directoryURL = fileURL.deletingLastPathComponent()
            }

            guard panel.runModal() == .OK, let url = panel.url else { return }
            directorySetup?(url)
        }

        @MainActor
        private func openFile() {
            let panel = NSOpenPanel()
            let extensions = [
                "md", "markdown",
                "swift", "py", "js", "ts", "rs", "go",
                "c", "cpp", "h", "hpp",
                "java", "rb", "json", "yaml", "yml",
                "html", "css", "sh", "kt",
                "toml", "xml", "sql", "r", "lua", "zig",
                "txt",
            ]
            var types: [UTType] = []
            for ext in extensions {
                if let utType = UTType(filenameExtension: ext), !types.contains(utType) {
                    types.append(utType)
                }
            }
            if !types.isEmpty { panel.allowedContentTypes = types }
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false

            guard panel.runModal() == .OK, let url = panel.url else { return }
            try? documentState?.loadFile(at: url)
        }
    }
#endif
