// swiftlint:disable file_length
#if os(macOS)
    import AppKit
    import SwiftUI

    /// `NSViewRepresentable` wrapping a read-only, selectable `NSTextView` backed by
    /// TextKit 2 for continuous cross-block text selection in the preview pane.
    ///
    /// The text view displays an `NSAttributedString` produced by
    /// ``MarkdownTextStorageBuilder`` and supports native macOS selection behaviors:
    /// click-drag, Shift-click, Cmd+A, Cmd+C. Non-text elements (Mermaid diagrams,
    /// images) are represented by `NSTextAttachment` placeholders; overlays are
    /// positioned by the ``OverlayCoordinator``.
    ///
    /// The ``Coordinator`` owns an ``EntranceAnimator`` that enumerates layout
    /// fragments after content is set to apply staggered cover-layer animations.
    struct SelectableTextView: NSViewRepresentable {
        let attributedText: NSAttributedString
        let attachments: [AttachmentInfo]
        let blocks: [IndexedBlock]
        let theme: AppTheme
        let isFullReload: Bool
        let reduceMotion: Bool
        let appSettings: AppSettings
        let documentState: DocumentState
        let findQuery: String
        let findCurrentIndex: Int
        let findIsVisible: Bool
        let findState: FindState
        let outlineState: OutlineState
        let headingOffsets: [Int: Int]
        /// Per-block spans, for computing heading y-positions without TextKit layout.
        let documentHeightModel: DocumentHeightModel
        /// Comments resolved against the rendered text, drawn as a background fill.
        let resolvedComments: ResolvedComments?
        /// The rendered anchor tape, for capturing a selector when authoring.
        let anchorTape: AnchorTape?
        /// Comment store, which can differ from `documentState` in an embedded reader.
        let commentStore: DocumentState
        /// Maps a selector captured in an embedded fragment into the owning
        /// document's normalized anchor space.
        let commentSelectorTransform: ((CommentSelector) -> CommentSelector?)?
        /// Bumped by the preview when only comments changed; swaps the resolved
        /// index and redraws — no storage edit, so the viewport never jumps.
        let commentRevision: Int
        /// Shared with the scroll-marker track: the coordinator publishes positions
        /// here and reads back the track's scroll-to requests.
        let mapState: PreviewMapState
        /// Non-nil while a progressive open is in flight: `attributedText` is the
        /// installed prefix, and the coordinator drives this session's tail into
        /// the live storage. Nil for the ordinary whole-document install.
        let progressiveSession: ProgressiveTextStorageBuild?
        /// Called once the tail completes, with the finished session and its
        /// full result, so the preview can publish the final storage result,
        /// anchor tape, and comments. The session is passed so the receiver
        /// can drop a finish that's no longer the one it's waiting on.
        let onProgressiveOpenFinished: (
            (ProgressiveTextStorageBuild, TextStorageResult) -> Void
        )?
        @Binding var isLoadingGateActive: Bool

        // MARK: - NSViewRepresentable

        func makeCoordinator() -> Coordinator {
            Coordinator()
        }

        // swiftlint:disable:next function_body_length
        func makeNSView(context: Context) -> NSScrollView {
            let (scrollView, textView) = Self.makeScrollableCodeBlockTextView()

            Self.configureTextView(textView)
            Self.configureScrollView(scrollView)

            let coordinator = context.coordinator
            coordinator.textView = textView
            coordinator.documentState = documentState
            // Table overlays live outside the text view; route a link clicked
            // in a table cell through the same navigation policy as a document
            // link (relative paths resolve against the current file at click
            // time via the coordinator's live documentState).
            coordinator.overlayCoordinator.containerState.openTableLink = { [weak coordinator] url in
                coordinator?.openMarkdownLink(url) ?? false
            }
            coordinator.animator.textView = textView
            textView.delegate = coordinator
            coordinator.overlayCoordinator.onLayoutInvalidation = { [weak coordinator] in
                guard let coordinator else { return }
                if let textView = coordinator.textView as? CodeBlockBackgroundTextView {
                    // Attachment height changes shift fragment y-positions below: cached
                    // code-block geometry must be rebuilt (rects only — the block ranges
                    // are untouched by a height-only attribute edit), the scroller
                    // re-estimated now that an attachment resolved its real height, and
                    // the shared per-block offsets dropped. The re-estimate is debounced,
                    // so without this the immediate map/heading rebuilds below would read
                    // pre-resolution tops.
                    textView.invalidateCodeBlockRects()
                    textView.scheduleRefreshEstimatedHeight()
                    textView.blockOffsets = nil
                }
                // Same shift moves every block below the attachment: drop the heading
                // position cache so navigation re-measures at resolved heights.
                coordinator.invalidateHeadingPositionCache()
                // Resolved heights move every mark below the attachment too.
                coordinator.scheduleDocumentMapRebuild()
                guard !coordinator.gate.isGateActive else { return }
                guard coordinator.animator.isAnimating else { return }
                coordinator.animator.animateVisibleFragments()
                coordinator.overlayCoordinator.applyEntranceAnimation(
                    attachmentDelays: coordinator.animator.attachmentDelays,
                    fadeInDuration: AnimationConstants.fadeInDuration
                )
            }
            (scrollView as? LiveResizeScrollView)?.overlayCoordinator =
                coordinator.overlayCoordinator
            textView.overlayCoordinator = coordinator.overlayCoordinator

            coordinator.outlineState = outlineState
            coordinator.headingOffsets = headingOffsets
            coordinator.documentHeightModel = documentHeightModel
            coordinator.mapState = mapState
            // The track calls this to jump the preview; resolve the scroll view at
            // call time rather than capturing it, so a later rebuild can't strand it.
            mapState.scrollTo = { [weak coordinator] scrollY in
                guard let coordinator,
                      let scrollView = coordinator.textView?.enclosingScrollView
                else { return }
                coordinator.scrollTo(scrollY: scrollY, in: scrollView)
            }
            // Thumb drags move the clip view directly — unanimated, clamped —
            // like a native scroller knob; the scroll-spy runs as for any
            // user-driven scroll.
            mapState.scrubTo = { [weak coordinator] scrollY in
                guard let coordinator,
                      let scrollView = coordinator.textView?.enclosingScrollView
                else { return }
                let clipView = scrollView.contentView
                let maxY = max(
                    (scrollView.documentView?.frame.height ?? 0) - clipView.bounds.height, 0
                )
                clipView.setBoundsOrigin(NSPoint(x: 0, y: min(max(scrollY, 0), maxY)))
                scrollView.reflectScrolledClipView(clipView)
            }

            applyTheme(to: textView, scrollView: scrollView)
            textView.findState = findState
            textView.printBlocks = blocks
            textView.resolvedComments = resolvedComments
            textView.anchorTape = anchorTape
            textView.documentState = documentState
            textView.commentStore = commentStore
            textView.commentSelectorTransform = commentSelectorTransform
            textView.commentTheme = theme

            textView.documentHeightModel = documentHeightModel
            configureProgressiveOpen(textView: textView)
            OpenTimeline.shared.time("install") {
                textView.textStorage?.setAttributedString(attributedText)
            }
            textView.realizeViewportAfterContainerResize(hardInvalidate: false)
            textView.refreshSettledHeight()
            textView.window?.invalidateCursorRects(for: textView)
            applyEntranceOrGate(
                coordinator: coordinator, textView: textView, scrollView: scrollView
            )
            coordinator.lastAppliedText = attributedText
            // Seed the reload anchor's state on the cold path too, so a view rebuilt
            // over already-rendered content still preserves scroll on the next reload.
            coordinator.appliedBlocks = blocks
            coordinator.lastFileURL = documentState.currentFileURL
            coordinator.lastCommentRevision = commentRevision
            coordinator.wireScrollSpy()
            coordinator.scheduleDocumentMapRebuild()
            OpenTimeline.shared.mark("renderComplete")
            RenderCompletionSignal.shared.signalRenderComplete()
            beginProgressiveTailIfNeeded(coordinator: coordinator)

            return scrollView
        }

        static func dismantleNSView(_: NSScrollView, coordinator: Coordinator) {
            // A recreated view (or unmount) must not leave the tail task
            // appending into the orphaned storage — and consuming session
            // blocks the replacement view's driver will never see.
            coordinator.cancelProgressiveTail()
        }

        // swiftlint:disable:next function_body_length
        func updateNSView(_ scrollView: NSScrollView, context: Context) {
            guard let textView = scrollView.documentView as? CodeBlockBackgroundTextView else {
                return
            }

            let coordinator = context.coordinator
            coordinator.headingOffsets = headingOffsets

            applyTheme(to: textView, scrollView: scrollView)
            textView.findState = findState
            textView.printBlocks = blocks
            textView.resolvedComments = resolvedComments
            textView.anchorTape = anchorTape
            textView.documentState = documentState
            textView.commentStore = commentStore
            textView.commentSelectorTransform = commentSelectorTransform
            textView.commentTheme = theme

            // A complete session whose publish is still pending (the print
            // drain defers it past the modal) leaves the published prefix
            // !== the pre-set full lastAppliedText; the storage already holds
            // the whole document, so reinstalling the stale prefix here would
            // truncate it mid-print.
            let publishPending = progressiveSession?.isComplete == true
            let isNewContent = coordinator.lastAppliedText !== attributedText
                && !publishPending
            if isNewContent {
                // The height model is content-derived; refresh it (and drop the heading
                // position cache it feeds) on any text change, not only when the heading
                // set changes.
                coordinator.documentHeightModel = documentHeightModel
                coordinator.invalidateHeadingPositionCache()
                applyNewContent(
                    coordinator: coordinator, textView: textView, scrollView: scrollView
                )
                coordinator.scheduleDocumentMapRebuild()
                beginProgressiveTailIfNeeded(coordinator: coordinator)
            } else if coordinator.lastCommentRevision != commentRevision {
                coordinator.lastCommentRevision = commentRevision
                repaintCommentHighlights(textView: textView)
                // Comment set changed: republish so comment marks track the edit.
                coordinator.scheduleDocumentMapRebuild()
            }

            coordinator.handleFindUpdate(
                findQuery: findQuery,
                findCurrentIndex: findCurrentIndex,
                findIsVisible: findIsVisible,
                findState: findState,
                theme: theme,
                isNewContent: isNewContent
            )

            // Consume pending scroll-to-heading target from outline navigation.
            // Skip if already scrolled to this target to prevent double-scroll.
            if let targetBlockIndex = outlineState.pendingScrollTarget,
               targetBlockIndex != coordinator.lastScrolledTarget
            {
                // Mark the target scrolled only when the scroll actually started, so
                // a deferred attempt (offsets not ready) stays re-triggerable.
                if coordinator.scrollToHeading(blockIndex: targetBlockIndex, in: scrollView) {
                    coordinator.lastScrolledTarget = targetBlockIndex
                }
                // Release this one-shot when its async window closes, but only if a
                // newer selection hasn't replaced it: an unconditional clear could
                // drop a rapid re-target's scroll or wipe a newer target's
                // double-scroll guard. Resetting lastScrolledTarget the same way lets
                // a later re-selection of the same heading scroll again.
                Task { @MainActor in
                    if outlineState.pendingScrollTarget == targetBlockIndex {
                        outlineState.pendingScrollTarget = nil
                    }
                    if coordinator.lastScrolledTarget == targetBlockIndex {
                        coordinator.lastScrolledTarget = nil
                    }
                }
            }
        }
    }

    // MARK: - View Configuration

    extension SelectableTextView {
        private static func makeScrollableCodeBlockTextView() -> (
            NSScrollView, CodeBlockBackgroundTextView
        ) {
            // widthTracksTextView is unreliable for a non-simple container, so the
            // width is set explicitly via `syncTextContainerSize`.
            let textContainer = GestureLazyTextContainer(
                size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
            )
            textContainer.widthTracksTextView = false
            textContainer.heightTracksTextView = false

            let layoutManager = NSTextLayoutManager()
            layoutManager.textContainer = textContainer

            let contentStorage = NSTextContentStorage()
            contentStorage.addTextLayoutManager(layoutManager)

            let textView = CodeBlockBackgroundTextView(
                frame: .zero,
                textContainer: textContainer
            )
            textView.observeTextStorageEdits()
            textView.autoresizingMask = [.width]
            textView.minSize = NSSize(width: 0, height: 0)
            textView.maxSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )

            let scrollView = LiveResizeScrollView()
            scrollView.documentView = textView

            return (scrollView, textView)
        }

        private static func configureTextView(_ textView: NSTextView) {
            textView.wantsLayer = true
            textView.layerContentsRedrawPolicy = .duringViewResize
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = true
            textView.usesFontPanel = false
            textView.usesRuler = false
            textView.allowsUndo = false
            textView.isAutomaticLinkDetectionEnabled = false
            textView.textContainerInset = NSSize(width: 32, height: 32)
            textView.isRichText = true
            textView.isHorizontallyResizable = false
            textView.isVerticallyResizable = true
            // The container doesn't track the view width; size it now that
            // the inset is set, then keep it in sync from setFrameSize.
            (textView as? CodeBlockBackgroundTextView)?.syncTextContainerSize()
            textView.isAutomaticSpellingCorrectionEnabled = false
            textView.isAutomaticTextReplacementEnabled = false
            textView.isAutomaticQuoteSubstitutionEnabled = false
            textView.isAutomaticDashSubstitutionEnabled = false
        }

        private static func configureScrollView(_ scrollView: NSScrollView) {
            // No native scroller: the marker-track gutter (or minimap) draws the
            // scroll thumb, and the system one would double it just left of the bar.
            scrollView.hasVerticalScroller = false
            scrollView.hasHorizontalScroller = false
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.layerContentsRedrawPolicy = .duringViewResize
            scrollView.contentView.layerContentsRedrawPolicy = .duringViewResize
        }

        private func applyNewContent(
            coordinator: Coordinator,
            textView: CodeBlockBackgroundTextView,
            scrollView: NSScrollView
        ) {
            let textChanged = textView.textStorage?.string != attributedText.string

            // Same-file reload: capture the reader's top line before the swap so the
            // new content re-pins to it instead of snapping to the top. Only when the
            // text actually changed, the same file is reloading (not a fresh open or a
            // file switch), and we're not playing a from-scratch entrance.
            let isInPlaceReload = textChanged
                && coordinator.lastAppliedText != nil
                && !isFullReload
                && coordinator.lastFileURL == documentState.currentFileURL
            let reloadAnchor = isInPlaceReload
                ? coordinator.captureReloadAnchor(in: scrollView)
                : nil

            // The storage is about to be replaced; a still-running tail would
            // append the old document's blocks into it.
            coordinator.cancelProgressiveTail()
            coordinator.gate.reset()
            coordinator.lastScrolledTarget = nil
            isLoadingGateActive = false
            scrollView.alphaValue = 1

            if !isFullReload {
                coordinator.animator.reset()
            }

            coordinator.overlayCoordinator.hideAllOverlays()
            // Stop any in-flight footnote pulse before swapping storage; its
            // delayed fade would otherwise write stale ranges into new content.
            coordinator.cancelFootnotePulse()
            // Likewise stop an in-flight jump scroll; it targets the old layout and
            // would yank the viewport after the swap resets it.
            textView.cancelCommentScroll()
            // A content swap invalidates the captured anchor's text location; drop it
            // so an in-flight sidebar slide's tile() doesn't re-pin against the
            // replaced document (the stale NSTextLocation would enumerate out of range).
            // Clear the gesture flag too — a reload mid-slide must not latch the per-frame
            // map/height suppression on past the now-stale slide completion.
            textView.sidebarResizeAnchor = nil
            textView.isSidebarResizeInFlight = false
            textView.estimatedHeightFloor = nil
            // Drop the shared offsets too. The refreshEstimatedHeight below recomputes them,
            // but it bails at zero width (narrow pane, hidden tab), which would otherwise
            // leave the previous document's offsets live for the queued map rebuild.
            textView.blockOffsets = nil
            // Dismiss an open comment overlay; its position points into the old
            // layout and its body may no longer match the new content. A body edit
            // from the popover only changed the sidecar (layout unchanged), so it
            // asks to keep the overlay through that one rebuild.
            if textView.keepCommentOverlayThroughRebuild {
                textView.keepCommentOverlayThroughRebuild = false
                // Clear any row-hover emphasis before the storage swap; otherwise
                // the stale hovered id paints onto the rebuilt content.
                textView.setHoveredComment(nil)
            } else {
                textView.dismissCommentOverlay()
            }
            textView.documentHeightModel = documentHeightModel
            configureProgressiveOpen(textView: textView)
            OpenTimeline.shared.time("install") {
                textView.textStorage?.setAttributedString(attributedText)
            }
            textView.realizeViewportAfterContainerResize(hardInvalidate: false)
            textView.refreshSettledHeight()
            textView.window?.invalidateCursorRects(for: textView)

            // The reload anchor (captured above) maps block ids in these new blocks.
            coordinator.appliedBlocks = blocks

            if textChanged {
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                if let reloadAnchor {
                    // In-place reload: hold the reader's line instead of jumping to top.
                    coordinator.restoreReloadAnchor(
                        id: reloadAnchor.id, ordinal: reloadAnchor.ordinal,
                        delta: reloadAnchor.delta, in: scrollView
                    )
                } else {
                    scrollView.contentView.scroll(to: .zero)
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
            }

            applyEntranceOrGate(
                coordinator: coordinator, textView: textView, scrollView: scrollView
            )
            // A comment add while Find is open rebuilds (this path) instead of
            // taking the comment-only repaint, so consume a paste-reveal here too
            // — the new resolved index is already installed above.
            textView.revealPendingComment()
            coordinator.lastAppliedText = attributedText
            coordinator.lastFileURL = documentState.currentFileURL
            OpenTimeline.shared.mark("renderComplete")
            RenderCompletionSignal.shared.signalRenderComplete()
        }

        /// Mark the text view for the install that's about to run: during a
        /// progressive open the storage holds only a prefix (whole-string measures
        /// suppressed, selection gated until the tail lands); otherwise restore the
        /// ordinary whole-document state.
        private func configureProgressiveOpen(textView: CodeBlockBackgroundTextView) {
            let isProgressive = progressiveSession?.isComplete == false
            textView.isProgressiveOpenActive = isProgressive
            textView.progressiveOpenScaleFactor = appSettings.scaleFactor
            textView.isSelectable = !isProgressive
        }

        /// Hand the session to the coordinator's tail driver after the prefix is
        /// installed and wired.
        private func beginProgressiveTailIfNeeded(coordinator: Coordinator) {
            guard let session = progressiveSession else { return }
            coordinator.beginProgressiveTail(
                session: session, onFinished: onProgressiveOpenFinished
            )
        }

        /// Apply a comment-only change (visible text unchanged) by swapping the
        /// resolved-comment index and redrawing the viewport. No storage edit, so no
        /// attachment re-estimation and no scroll jump — the whole point of drawing
        /// comments instead of baking them.
        private func repaintCommentHighlights(textView: CodeBlockBackgroundTextView) {
            textView.resolvedComments = resolvedComments
            // The rebuild path clears hover emphasis before swapping; this path
            // skips that, so clear it here or a hovered row stays emphasized.
            textView.setHoveredComment(nil)
            // The add-comment flow sets this expecting applyNewContent to consume
            // it; the comment-only path skips that pass, so clear it here.
            textView.keepCommentOverlayThroughRebuild = false
            textView.setNeedsDisplay(textView.enclosingScrollView?.documentVisibleRect ?? textView.bounds)
            textView.commentBadgeOverlay?.needsDisplay = true
            // A paste-created comment opens once resolved, so the author sees it.
            textView.revealPendingComment()
            RenderCompletionSignal.shared.signalRenderComplete()
        }

        private func applyEntranceOrGate(
            coordinator: Coordinator,
            textView: NSTextView,
            scrollView: NSScrollView
        ) {
            let hasAsyncOverlay = attachments.contains(where: \.block.isAsync)
            let shouldGate = isFullReload && !reduceMotion && hasAsyncOverlay
            if shouldGate {
                textView.alphaValue = 0
                scrollView.alphaValue = 0
                refreshOverlays(coordinator: coordinator, in: textView)
                wireGate(coordinator: coordinator, textView: textView, scrollView: scrollView)
                if coordinator.overlayCoordinator.viewportOverlaysReady(in: scrollView) {
                    coordinator.gate.markReady()
                }
            } else {
                if isFullReload {
                    coordinator.animator.beginEntrance(reduceMotion: reduceMotion)
                }
                refreshOverlays(coordinator: coordinator, in: textView)
                coordinator.animator.animateVisibleFragments()
                if coordinator.animator.isAnimating {
                    coordinator.overlayCoordinator.applyEntranceAnimation(
                        attachmentDelays: coordinator.animator.attachmentDelays,
                        fadeInDuration: AnimationConstants.fadeInDuration
                    )
                }
            }
        }

        private func wireGate(
            coordinator: Coordinator,
            textView: NSTextView,
            scrollView: NSScrollView
        ) {
            coordinator.gate.reset()
            coordinator.gate.beginGate()
            isLoadingGateActive = true
            let loadingBinding = _isLoadingGateActive

            coordinator.overlayCoordinator.onOverlayReady = { [weak coordinator] in
                guard let coordinator else { return }
                if coordinator.overlayCoordinator.viewportOverlaysReady(in: scrollView) {
                    coordinator.gate.markReady()
                }
            }

            coordinator.gate.onReady = { [weak coordinator] in
                guard let coordinator else { return }
                loadingBinding.wrappedValue = false
                scrollView.alphaValue = 1
                textView.alphaValue = 1
                coordinator.animator.beginEntrance(reduceMotion: false)
                coordinator.animator.animateVisibleFragments()
                if coordinator.animator.isAnimating {
                    coordinator.overlayCoordinator.applyEntranceAnimation(
                        attachmentDelays: coordinator.animator.attachmentDelays,
                        fadeInDuration: AnimationConstants.fadeInDuration
                    )
                }
            }
        }

        private func refreshOverlays(coordinator: Coordinator, in textView: NSTextView) {
            coordinator.overlayCoordinator.findState = findState
            coordinator.overlayCoordinator.updateOverlays(
                attachments: attachments,
                appSettings: appSettings,
                documentState: documentState,
                in: textView
            )
        }

        private func applyTheme(
            to textView: NSTextView,
            scrollView: NSScrollView
        ) {
            let colors = theme.colors
            let bgColor = PlatformTypeConverter.color(from: colors.background)
            let accentColor = PlatformTypeConverter.color(from: colors.accent)

            textView.backgroundColor = bgColor
            scrollView.backgroundColor = bgColor
            scrollView.drawsBackground = true

            textView.selectedTextAttributes = [
                .backgroundColor: accentColor.withAlphaComponent(0.3),
            ]

            textView.insertionPointColor = accentColor

            let linkNSColor = PlatformTypeConverter.color(from: colors.linkColor)
            textView.linkTextAttributes = [
                .foregroundColor: linkNSColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .cursor: NSCursor.pointingHand,
            ]
        }
    }

    // MARK: - Gesture-Lazy Text Container

    /// Reports `isSimpleRectangularTextContainer == false` at rest, so
    /// `NSTextLayoutManager` lays out contiguously from the top instead of lazily with
    /// estimated off-viewport heights — the estimated path leaves the document-view
    /// frame height unstable (TextKit re-asserts a smaller estimate after a reflow),
    /// which makes a post-reflow scroll snap, and a scroll past TextKit's internal
    /// estimate (which the `estimatedHeightFloor`-sized frame allows) shows blank
    /// space where no fragments exist.
    ///
    /// During a width gesture (comment-rail slide, window live-resize) that trade
    /// inverts: contiguous layout makes every per-frame position↔location mapping
    /// O(prefix above the viewport) — seconds per frame on megabyte documents — while
    /// the gesture's anchor pin is built for estimate-backed positions and the settle
    /// restores exact geometry once. So the container reports simple (lazy) while
    /// ``prefersLazyLayout`` is set, bounding each gesture frame to the viewport.
    final class GestureLazyTextContainer: NSTextContainer {
        var prefersLazyLayout = false

        override var isSimpleRectangularTextContainer: Bool {
            prefersLazyLayout ? super.isSimpleRectangularTextContainer : false
        }
    }

    // MARK: - Live Resize Scroll View

    /// NSScrollView subclass that forces TextKit 2 to lay out text in the visible
    /// viewport during live window resize. Without this, the viewport layout
    /// controller defers text layout for newly-exposed areas until resize ends,
    /// causing blank regions while dragging.
    private final class LiveResizeScrollView: NSScrollView {
        weak var overlayCoordinator: OverlayCoordinator?
        private var liveResizeBoundsOrigin: NSPoint?

        override var preservesContentDuringLiveResize: Bool {
            true
        }

        override func viewWillStartLiveResize() {
            super.viewWillStartLiveResize()
            overlayCoordinator?.enterLiveResize()
            // The estimate (and the per-block offsets it caches) is for the old width; free
            // both for the drag. Mirrors beginSidebarResize: a drag that ends without
            // viewDidEndLiveResize firing then leaves the cache nil — a reader recomputes at
            // the new width — rather than stale at the old width.
            if let textView = documentView as? CodeBlockBackgroundTextView {
                textView.estimatedHeightFloor = nil
                textView.blockOffsets = nil
                // Viewport-bounded layout for the drag; the settle restores exact geometry.
                textView.prefersLazyGestureLayout = true
            }
        }

        override func tile() {
            super.tile()
            // Same per-frame viewport layout as the live-resize path, but anchored to
            // a text line rather than a scroll point so the reflow doesn't drift
            // vertically.
            if let textView = documentView as? CodeBlockBackgroundTextView,
               textView.sidebarResizeAnchor != nil
            {
                // Apply heights queued since the last frame first, so the
                // re-pin below absorbs attachments above the anchor that just
                // rewrapped — one coordinated relayout per frame instead of
                // each height update shifting the text mid-frame.
                overlayCoordinator?.drainDeferredHeights()
                textView.restoreSidebarResizeAnchor(exact: false)
                overlayCoordinator?.repositionOverlays()
                return
            }
            // Backstop: viewDidEndLiveResize doesn't always fire (focus loss,
            // window close mid-drag). If the flag drifted out of sync, drain
            // here so deferred heights don't pile up forever — and re-derive
            // the settled height, which also covers a progressive tail that
            // finished mid-resize and skipped its exact pass waiting for a
            // settle that never came. Memoized by width, so the steady-state
            // call is a guard check. Skipped while the comment-rail slide is
            // in flight (its anchor can be transiently nil at the gesture's
            // edges): a settle here would re-arm the height floor and drop
            // lazy layout mid-slide; endSidebarResize owns that settle.
            if !inLiveResize,
               (documentView as? CodeBlockBackgroundTextView)?.isResizeGestureActive != true
            {
                overlayCoordinator?.exitLiveResize()
                (documentView as? CodeBlockBackgroundTextView)?.prefersLazyGestureLayout = false
                (documentView as? CodeBlockBackgroundTextView)?.refreshSettledHeight()
            }
            guard inLiveResize,
                  let textView = documentView as? NSTextView
            else { return }
            // Heights queued since the last frame apply now, batched, so
            // attachments track the drag instead of snapping on mouse-up.
            overlayCoordinator?.drainDeferredHeights()
            textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
            // Reposition overlays in the same frame as the text repaints,
            // not on the next runloop turn via the frame-change observer.
            overlayCoordinator?.repositionOverlays()
            liveResizeBoundsOrigin = contentView.bounds.origin
        }

        override func viewDidEndLiveResize() {
            super.viewDidEndLiveResize()
            // Back to contiguous layout before the settle's exact passes.
            (documentView as? CodeBlockBackgroundTextView)?.prefersLazyGestureLayout = false
            // exitLiveResize drains any queued heights and runs a final
            // layoutViewport + repositionOverlays so overlays sit on the
            // settled fragments before the scroll-origin restore below.
            overlayCoordinator?.exitLiveResize()
            // Re-estimate the height at the settled width so the scroller is right.
            (documentView as? CodeBlockBackgroundTextView)?.refreshSettledHeight()

            if let savedOrigin = liveResizeBoundsOrigin {
                contentView.setBoundsOrigin(savedOrigin)
                reflectScrolledClipView(contentView)
                liveResizeBoundsOrigin = nil
            }
            (documentView as? CodeBlockBackgroundTextView)?.onResizeSettled?()
        }
    }
#endif
