import SwiftUI
import TablesEngine

/// A column letter button with a drag-to-resize grip on its trailing edge.
/// Long-press (or right-click) opens the structure menu; so does a double tap.
struct ColumnHeaderCell: View {
    let title: String
    let width: Double
    let height: Double
    let isSelected: Bool
    /// Marks the seam where a hidden column was collapsed away.
    let isHiddenNeighbor: Bool
    let onSelect: () -> Void
    let onResize: (Double) -> Void
    /// Resizes the column before this one, from a grip on this one's leading
    /// edge: the line between two columns can be caught from either side.
    /// Nil for the first column.
    var onResizePrevious: ((Double) -> Void)? = nil
    let onFit: () -> Void
    var onMove: ((Double) -> Void)? = nil
    var onMoveEnd: (() -> Void)? = nil
    /// Built on demand rather than handed over ready-made: the grid rebuilds
    /// every visible header on each scroll frame, and a menu's worth of
    /// localized titles and closures per header is a cost paid for something
    /// the user sees only when they open it.
    let actions: () -> [HeaderMenuAction]

    @State private var menuTrigger = 0

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: isSelected ? .bold : .medium))
            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            .frame(width: width, height: height)
            .background(isSelected ? Color.accentColor.opacity(0.16) : .clear)
            .contentShape(.rect)
            .background { NativeMenuPresenter(actions: actions, trigger: menuTrigger) }
            .modifier(HeaderMoveDrag(isVertical: false, onMove: onMove, onMoveEnd: onMoveEnd))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.gridLine).frame(height: 1) }
            .overlay(alignment: .trailing) { HiddenSeam(isVertical: true, isVisible: isHiddenNeighbor) }
            .overlay(alignment: .trailing) {
                ResizeGrip(isVertical: true, extent: width, onResize: onResize, onDoubleTap: onFit)
            }
            .overlay(alignment: .leading) {
                if onMove == nil, let onResizePrevious {
                    ResizeGrip(isVertical: true, extent: width, onResize: onResizePrevious)
                }
            }
            // After the grips, so taps that land on them still reach the header.
            .onTapGesture(count: 2) { menuTrigger += 1 }
            .onTapGesture(perform: onSelect)
            .contextMenu { HeaderActionMenu(actions: actions()) }
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isButton)
    }
}

/// A row number button with a drag-to-resize grip on its bottom edge.
struct RowHeaderCell: View {
    let title: String
    let width: Double
    let height: Double
    let isSelected: Bool
    let isHiddenNeighbor: Bool
    let onSelect: () -> Void
    let onResize: (Double) -> Void
    /// Resizes the row above, from a grip on this one's top edge, for the
    /// reason `ColumnHeaderCell.onResizePrevious` gives. Nil for the first row.
    var onResizePrevious: ((Double) -> Void)? = nil
    var onMove: ((Double) -> Void)? = nil
    var onMoveEnd: (() -> Void)? = nil
    /// Built on demand, for the reason `ColumnHeaderCell.actions` gives.
    let actions: () -> [HeaderMenuAction]

    @State private var menuTrigger = 0

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: isSelected ? .bold : .medium))
            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            .frame(width: width, height: height)
            .background(isSelected ? Color.accentColor.opacity(0.16) : .clear)
            .contentShape(.rect)
            .background { NativeMenuPresenter(actions: actions, trigger: menuTrigger) }
            .modifier(HeaderMoveDrag(isVertical: true, onMove: onMove, onMoveEnd: onMoveEnd))
            .overlay(alignment: .trailing) { Rectangle().fill(Color.gridLine).frame(width: 1) }
            .overlay(alignment: .bottom) { HiddenSeam(isVertical: false, isVisible: isHiddenNeighbor) }
            .overlay(alignment: .bottom) {
                ResizeGrip(isVertical: false, extent: height, onResize: onResize)
            }
            .overlay(alignment: .top) {
                if onMove == nil, let onResizePrevious {
                    ResizeGrip(isVertical: false, extent: height, onResize: onResizePrevious)
                }
            }
            // After the grips, so taps that land on them still reach the header.
            .onTapGesture(count: 2) { menuTrigger += 1 }
            .onTapGesture(perform: onSelect)
            .contextMenu { HeaderActionMenu(actions: actions()) }
            .accessibilityLabel(String(format: Self.labelFormat, title))
            .accessibilityAddTraits(.isButton)
    }

    /// Looked up once: every visible row header asks for it on every frame.
    private static let labelFormat = String(localized: "Grid.RowHeader.Accessibility")
}

/// A doubled hairline marking where hidden rows or columns were collapsed.
private struct HiddenSeam: View {
    let isVertical: Bool
    let isVisible: Bool

    var body: some View {
        Group {
            if isVertical {
                HStack(spacing: 1) {
                    Rectangle().frame(width: 1.5)
                    Rectangle().frame(width: 1.5)
                }
            } else {
                VStack(spacing: 1) {
                    Rectangle().frame(height: 1.5)
                    Rectangle().frame(height: 1.5)
                }
            }
        }
        .foregroundStyle(Color.accentColor.opacity(0.75))
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(false)
    }
}

/// Attaches a double-tap handler only when there is one, so the view below
/// keeps receiving the gesture otherwise.
private struct DoubleTapAction: ViewModifier {
    let perform: (() -> Void)?

    func body(content: Content) -> some View {
        if let perform {
            content.onTapGesture(count: 2, perform: perform)
        } else {
            content
        }
    }
}

private struct HeaderMoveDrag: ViewModifier {
    let isVertical: Bool
    let onMove: ((Double) -> Void)?
    let onMoveEnd: (() -> Void)?

    func body(content: Content) -> some View {
        if let onMove, let onMoveEnd {
            content.highPriorityGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .onChanged { value in
                        onMove(isVertical ? value.translation.height : value.translation.width)
                    }
                    .onEnded { _ in onMoveEnd() }
            )
        } else {
            content
        }
    }
}

/// The thin hit area between headers that resizes the neighbouring line.
private struct ResizeGrip: View {
    let isVertical: Bool
    /// The header's size along the axis being resized. The grip is a fraction of
    /// it rather than a fixed width: on a short row a fixed grip would cover
    /// most of the header and swallow taps meant for the header itself.
    let extent: Double
    let onResize: (Double) -> Void
    /// Omitted when the grip has nothing to do on a double tap, so the header
    /// underneath keeps receiving it and can open its menu.
    var onDoubleTap: (() -> Void)?

    @State private var lastTranslation: Double = 0

    /// Never more than a third of the header, so most of it stays tappable,
    /// and never so thin it cannot be grabbed.
    private var thickness: Double { min(10, max(4, extent / 3)) }

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: isVertical ? thickness : nil, height: isVertical ? nil : thickness)
            .contentShape(.rect)
            .gesture(
                // Global space: the grip itself moves as the line resizes, so a
                // local-space translation would jump by the amount the view just
                // moved and the delta feedback loop would oscillate.
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { value in
                        let total = isVertical ? value.translation.width : value.translation.height
                        onResize(total - lastTranslation)
                        lastTranslation = total
                    }
                    .onEnded { _ in lastTranslation = 0 }
            )
            .modifier(DoubleTapAction(perform: onDoubleTap))
            #if os(macOS)
            .onHover { inside in
                if inside {
                    (isVertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
                } else {
                    NSCursor.pop()
                }
            }
            #endif
    }
}

/// The "+" at the far end of a header strip, adding one more line there.
struct HeaderAddButton: View {
    let width: Double
    let height: Double
    let accessibilityTitle: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 20, height: 20)
                .background(Color.accentColor.opacity(0.16), in: .circle)
                .frame(width: width, height: height)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
    }
}
