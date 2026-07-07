#if os(macOS)
    import AppKit

    /// Arbitrates scroll-wheel events while the cursor is over a wide table's
    /// horizontal-overflow area, giving browser-like *gesture-level* axis
    /// locking.
    ///
    /// The problem: a wide table's overflow lives in a SwiftUI
    /// `ScrollView(.horizontal)` whose backing `HostingScrollView` wins
    /// hit-testing under the cursor. It can't scroll vertically, so a vertical
    /// scroll started over the table is swallowed and the document never moves.
    /// AppKit's `wantsForwardedScrollEvents` forwarding fixes the vertical case
    /// but decides per event, so any vertical component of a mostly-horizontal
    /// swipe leaks to the document mid-gesture — panning feels fiddly.
    ///
    /// This monitor decides the axis once, at the start of a trackpad gesture,
    /// and holds it until the next gesture begins (through momentum). A
    /// horizontal-locked gesture is passed straight through so the table pans
    /// natively; a vertical-locked gesture is forwarded to the enclosing
    /// document scroll view and swallowed so the table doesn't eat it. Mouse
    /// wheels (no gesture phases) are arbitrated per event.
    ///
    /// Installed only while the cursor hovers an overflowing table (mirrors
    /// `RailScrollModel`), so only one is ever active and it can't fight the
    /// document's own scrolling elsewhere.
    @MainActor
    final class TableScrollForwarder {
        private enum Axis { case horizontal, vertical }

        /// A Sendable decision so the monitor closure can hand the (non-Sendable)
        /// `NSEvent` off to the main actor and get back only what it needs.
        private enum Disposition { case passThrough, consume }

        private nonisolated(unsafe) var monitor: Any?
        private var lockedAxis: Axis?
        private var accumX: CGFloat = 0
        private var accumY: CGFloat = 0
        /// The document scroll view we forward vertical scroll to, resolved once
        /// per gesture. Weak, so it retains nothing; cleared in `resetGesture()`.
        private weak var cachedDocument: NSScrollView?

        /// Accumulate this much gesture travel (points) before committing to an
        /// axis. Deciding on the first tiny delta made horizontal panning
        /// require an almost-perfectly-straight swipe (the opening sample of a
        /// horizontal swipe carries vertical noise); averaging a few points of
        /// travel smooths that out.
        private static let commitThreshold: CGFloat = 3

        /// Favor horizontal when committing: vertical scrolling is the default
        /// everywhere else, so a mostly-horizontal swipe over the table should
        /// lock to panning even when it's noticeably diagonal. `1.5` locks
        /// horizontal for gestures within ~56° of the horizontal axis; vertical
        /// needs to be steeper than that.
        private static let horizontalBias: CGFloat = 1.5

        deinit {
            // `onDisappear`/hover-exit normally tears this down, but a window-level
            // teardown can skip it; a monitor that outlives the view would keep
            // consuming wheel events app-wide.
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        func startMonitoring() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // Wheel events are delivered on the main thread/run loop.
                guard let self else { return event }
                let disposition = MainActor.assumeIsolated { self.handle(event) }
                return disposition == .consume ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            resetGesture()
        }

        private func resetGesture() {
            lockedAxis = nil
            accumX = 0
            accumY = 0
            cachedDocument = nil
        }

        private func handle(_ event: NSEvent) -> Disposition {
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY

            if event.hasPreciseScrollingDeltas {
                // Trackpad: accumulate a few points of travel, then lock the
                // axis and hold it — through `.changed`, `.ended`, and all
                // momentum — until the next `.began` resets it. That's what
                // makes a mostly-horizontal swipe stay horizontal even as the
                // fingers drift vertically.
                if event.phase.contains(.began) {
                    resetGesture()
                }
                if lockedAxis == nil {
                    accumX += dx
                    accumY += dy
                    if max(abs(accumX), abs(accumY)) >= Self.commitThreshold {
                        lockedAxis = Self.dominantAxis(x: accumX, y: accumY)
                    }
                }
                // Until committed, pass the event through: a horizontal swipe
                // pans the table immediately, and vertical is briefly absorbed
                // by the inner view (a few points) before it commits.
                guard let axis = lockedAxis else { return .passThrough }
                return disposition(for: axis, event: event)
            } else {
                // Mouse wheel: no gesture to lock; decide per event (same bias).
                return disposition(for: Self.dominantAxis(x: dx, y: dy), event: event)
            }
        }

        /// The axis a gesture commits to, favoring horizontal by `horizontalBias`.
        private static func dominantAxis(x: CGFloat, y: CGFloat) -> Axis {
            abs(x) * horizontalBias >= abs(y) ? .horizontal : .vertical
        }

        private func disposition(for axis: Axis, event: NSEvent) -> Disposition {
            switch axis {
            case .horizontal:
                // Let the table's inner scroll view pan.
                return .passThrough
            case .vertical:
                // Resolve the enclosing document scroll view once per gesture:
                // the monitor is pinned over one table, so it's invariant for
                // the gesture (avoids a hitTest + superview walk every momentum
                // frame).
                guard let document = cachedDocument
                    ?? Self.enclosingDocumentScrollView(for: event)
                else {
                    return .passThrough
                }
                cachedDocument = document
                document.scrollWheel(with: event)
                return .consume
            }
        }

        /// The document scroll view that encloses the view under the cursor —
        /// resolved by hit-testing the event and walking up to the first
        /// `NSScrollView` whose document view is an `NSTextView`. Walking up
        /// from the hit (rather than a window-wide search) targets the scroll
        /// view that actually contains this table, which matters in
        /// side-by-side mode where a second text scroll view exists.
        private static func enclosingDocumentScrollView(for event: NSEvent) -> NSScrollView? {
            guard let hit = event.window?.contentView?.hitTest(event.locationInWindow) else {
                return nil
            }
            var view: NSView? = hit
            while let current = view {
                if let scrollView = current as? NSScrollView,
                   scrollView.documentView is NSTextView
                {
                    return scrollView
                }
                view = current.superview
            }
            return nil
        }
    }
#endif
