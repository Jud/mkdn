#if os(macOS)
    import AppKit
    import SwiftUI

    enum AutobahnBoardCoordinateSpace {
        static let name = "autobahn-board"
    }

    enum AutobahnPinnedCardStyle: Equatable {
        case banner
        case card
    }

    enum AutobahnPinnedDropEdge: Equatable {
        case promote
        case leading
        case trailing
    }

    struct AutobahnPinnedDropPlacement: Equatable {
        let targetIndex: Int
        let insertionIndex: Int
        let edge: AutobahnPinnedDropEdge
    }

    struct AutobahnPinnedDropTarget: Equatable {
        let index: Int
        let style: AutobahnPinnedCardStyle
        let frame: CGRect

        func placement(at location: CGPoint) -> AutobahnPinnedDropPlacement {
            if style == .banner {
                return AutobahnPinnedDropPlacement(
                    targetIndex: index,
                    insertionIndex: 0,
                    edge: .promote
                )
            }
            let isLeading = location.x < frame.midX
            return AutobahnPinnedDropPlacement(
                targetIndex: index,
                insertionIndex: isLeading ? index : index + 1,
                edge: isLeading ? .leading : .trailing
            )
        }
    }

    struct AutobahnPinnedDropTargetPreferenceKey: PreferenceKey {
        static let defaultValue: [AutobahnPinnedDropTarget] = []

        static func reduce(
            value: inout [AutobahnPinnedDropTarget],
            nextValue: () -> [AutobahnPinnedDropTarget]
        ) {
            value.append(contentsOf: nextValue())
        }
    }

    struct AutobahnPinnedCard: View {
        let note: AutobahnPinnedNote
        let index: Int
        let style: AutobahnPinnedCardStyle
        let theme: AppTheme
        let isBeingDragged: Bool
        let dropEdge: AutobahnPinnedDropEdge?
        let onOpen: () -> Void
        let onDragChanged: (Int, CGPoint) -> Void
        let onDragEnded: (Int, CGPoint) -> Void

        @State private var isHovered = false

        var body: some View {
            AutobahnPinnedCardFace(note: note, style: style, theme: theme)
                .background(theme.colors.foreground.opacity(isHovered ? 0.035 : 0))
                .background(AutobahnCardDragBlocker())
                .contentShape(Rectangle())
                .simultaneousGesture(dragGesture)
                .opacity(isBeingDragged ? 0.38 : 1)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: AutobahnPinnedDropTargetPreferenceKey.self,
                            value: [AutobahnPinnedDropTarget(
                                index: index,
                                style: style,
                                frame: proxy.frame(
                                    in: .named(AutobahnBoardCoordinateSpace.name)
                                )
                            )]
                        )
                    }
                }
                .overlay {
                    if dropEdge == .promote {
                        RoundedRectangle(cornerRadius: style == .banner ? 7 : 8)
                            .stroke(theme.colors.accent, lineWidth: 2)
                    }
                }
                .overlay(alignment: .leading) {
                    if dropEdge == .leading {
                        Rectangle().fill(theme.colors.accent).frame(width: 2)
                    }
                }
                .overlay(alignment: .trailing) {
                    if dropEdge == .trailing {
                        Rectangle().fill(theme.colors.accent).frame(width: 2)
                    }
                }
                .onTapGesture(perform: onOpen)
                .onHover { isHovered = $0 }
                .pointingHandCursor()
                .help(style == .banner
                    ? "Edit the banner; drag it to change the primary pin"
                    : "Edit pinned card; drag it onto the banner to make it primary")
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onOpen() }
                .accessibilityHint(style == .banner
                    ? "Opens the primary pinned card; drag to reorder"
                    : "Opens the pinned card; drag onto the banner to make it primary")
        }

        private var dragGesture: some Gesture {
            DragGesture(
                minimumDistance: 5,
                coordinateSpace: .named(AutobahnBoardCoordinateSpace.name)
            )
            .onChanged { onDragChanged(index, $0.location) }
            .onEnded { onDragEnded(index, $0.location) }
        }
    }

    struct AutobahnPinnedCardFace: View {
        let note: AutobahnPinnedNote
        let style: AutobahnPinnedCardStyle
        let theme: AppTheme

        var body: some View {
            Group {
                if style == .banner {
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(note.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.colors.foreground)
                            .lineLimit(1)
                        if !note.summary.isEmpty {
                            Text(note.summary)
                                .font(.system(size: 12))
                                .foregroundStyle(theme.colors.foregroundSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                } else {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(note.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.colors.foreground)
                            .lineLimit(1)
                        if !note.summary.isEmpty {
                            Text(note.summary)
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.colors.foregroundSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .topLeading)
                    .padding(13)
                }
            }
            .background(
                theme.colors.foreground.opacity(style == .banner ? 0.018 : 0.025)
            )
            .overlay {
                RoundedRectangle(cornerRadius: style == .banner ? 7 : 8)
                    .stroke(theme.colors.border.opacity(0.62), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: style == .banner ? 7 : 8))
        }
    }

    enum AutobahnDropEdge: Equatable {
        case top
        case bottom
    }

    struct AutobahnDropPlacement: Equatable {
        let lane: String
        let beforeCardID: String?
        let targetCardID: String?
        let edge: AutobahnDropEdge?
    }

    struct AutobahnDropTarget: Equatable {
        let lane: String
        let cardID: String?
        let nextCardID: String?
        let frame: CGRect

        func placement(at location: CGPoint) -> AutobahnDropPlacement {
            guard let cardID else {
                return AutobahnDropPlacement(
                    lane: lane,
                    beforeCardID: nil,
                    targetCardID: nil,
                    edge: nil
                )
            }
            let edge: AutobahnDropEdge = location.y < frame.midY ? .top : .bottom
            return AutobahnDropPlacement(
                lane: lane,
                beforeCardID: edge == .top ? cardID : nextCardID,
                targetCardID: cardID,
                edge: edge
            )
        }
    }

    struct AutobahnDropTargetPreferenceKey: PreferenceKey {
        static let defaultValue: [AutobahnDropTarget] = []

        static func reduce(
            value: inout [AutobahnDropTarget],
            nextValue: () -> [AutobahnDropTarget]
        ) {
            value.append(contentsOf: nextValue())
        }
    }

    private final class AutobahnCardDragBlockingView: NSView {
        override var mouseDownCanMoveWindow: Bool {
            false
        }

        override var isOpaque: Bool {
            false
        }
    }

    private struct AutobahnCardDragBlocker: NSViewRepresentable {
        func makeNSView(context _: Context) -> AutobahnCardDragBlockingView {
            AutobahnCardDragBlockingView()
        }

        func updateNSView(_: AutobahnCardDragBlockingView, context _: Context) {}
    }

    struct AutobahnLaneView: View {
        let lane: AutobahnLane
        let width: CGFloat
        let showsLeadingRule: Bool
        let theme: AppTheme
        let onOpen: (AutobahnCard) -> Void
        let draggedCardID: String?
        let dropPlacement: AutobahnDropPlacement?
        let onDragChanged: (String, CGPoint) -> Void
        let onDragEnded: (String, CGPoint) -> Void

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

                ForEach(Array(lane.cards.enumerated()), id: \.element.id) { index, card in
                    AutobahnCardDropRow(
                        card: card,
                        laneName: lane.name,
                        nextCardID: lane.cards.indices.contains(index + 1)
                            ? lane.cards[index + 1].id : nil,
                        theme: theme,
                        onOpen: onOpen,
                        isBeingDragged: draggedCardID == card.id,
                        dropEdge: dropPlacement?.targetCardID == card.id
                            ? dropPlacement?.edge : nil,
                        onDragChanged: onDragChanged,
                        onDragEnded: onDragEnded
                    )
                }

                if !isShipped {
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .contentShape(Rectangle())
                        .background(
                            theme.colors.accent.opacity(
                                dropPlacement?.lane == lane.name
                                    && dropPlacement?.targetCardID == nil ? 0.05 : 0
                            )
                        )
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: AutobahnDropTargetPreferenceKey.self,
                                    value: [AutobahnDropTarget(
                                        lane: lane.name,
                                        cardID: nil,
                                        nextCardID: nil,
                                        frame: proxy.frame(
                                            in: .named(AutobahnBoardCoordinateSpace.name)
                                        )
                                    )]
                                )
                            }
                        }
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
        let nextCardID: String?
        let theme: AppTheme
        let onOpen: (AutobahnCard) -> Void
        let isBeingDragged: Bool
        let dropEdge: AutobahnDropEdge?
        let onDragChanged: (String, CGPoint) -> Void
        let onDragEnded: (String, CGPoint) -> Void

        @State private var isHovered = false

        var body: some View {
            Group {
                if card.isDone {
                    rowButton
                } else {
                    rowButton.simultaneousGesture(cardDragGesture)
                }
            }
            .opacity(isBeingDragged ? 0.42 : 1)
            .background {
                if !card.isDone {
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: AutobahnDropTargetPreferenceKey.self,
                            value: [AutobahnDropTarget(
                                lane: laneName,
                                cardID: card.id,
                                nextCardID: nextCardID,
                                frame: proxy.frame(
                                    in: .named(AutobahnBoardCoordinateSpace.name)
                                )
                            )]
                        )
                    }
                }
            }
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(dropEdge == .top
                        ? theme.colors.accent : theme.colors.border.opacity(0.42))
                    .frame(height: dropEdge == .top ? 2 : 1)
            }
            .overlay(alignment: .bottom) {
                if dropEdge == .bottom {
                    Rectangle()
                        .fill(theme.colors.accent)
                        .frame(height: 2)
                }
            }
            .onHover { isHovered = $0 }
        }

        private var cardDragGesture: some Gesture {
            DragGesture(
                minimumDistance: 5,
                coordinateSpace: .named(AutobahnBoardCoordinateSpace.name)
            )
            .onChanged { onDragChanged(card.id, $0.location) }
            .onEnded { onDragEnded(card.id, $0.location) }
        }

        private var rowButton: some View {
            AutobahnCardFace(card: card, theme: theme)
                .background(theme.colors.foreground.opacity(isHovered ? 0.035 : 0))
                .background(AutobahnCardDragBlocker())
                .contentShape(Rectangle())
                .onTapGesture { onOpen(card) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onOpen(card) }
                .accessibilityHint(card.isDone
                    ? "Opens the shipped card" : "Opens the card; drag to reorder")
        }
    }

    private struct AutobahnCardFace: View {
        let card: AutobahnCard
        let theme: AppTheme

        var body: some View {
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
        }
    }

    struct AutobahnCardDragGhost: View {
        let card: AutobahnCard
        let theme: AppTheme

        var body: some View {
            AutobahnCardFace(card: card, theme: theme)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(theme.colors.backgroundSecondary.opacity(0.96))
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.block))
                .overlay {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.block)
                        .stroke(theme.colors.border.opacity(0.7), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.22), radius: 14, y: 8)
                .opacity(0.94)
                .scaleEffect(1.015)
        }
    }

#endif
