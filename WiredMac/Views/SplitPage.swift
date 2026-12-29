import SwiftUI

/// A page with a part beside it whose width the user can change. The width is remembered.
///
/// The split view of the system does not fit here. It adds the width of the sidebar, below which the page continues, to
/// the smallest width of each part, so that the page gets wider than a small window.
struct SplitPage<Content: View, Side: View>: View {
	let settings: Settings
	let pane: SidePane
	var edge = HorizontalEdge.trailing
	/// Whether the part beside the page is there.
	var isShown = true
	@ViewBuilder let content: Content
	@ViewBuilder let side: Side

	var body: some View {
		HStack(spacing: 0) {
			if isShown, edge == .leading {
				sidePane
				divider
			}

			content
				.frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)

			if isShown, edge == .trailing {
				divider
				sidePane
			}
		}
		.background(Color(nsColor: .textBackgroundColor))
	}

	private var width: Binding<Double> {
		Binding(get: { settings.widths[pane.rawValue] ?? pane.usualWidth }, set: { settings.widths[pane.rawValue] = $0 })
	}

	private var sidePane: some View {
		side
			// It only gets narrower than the user wants if the window is too small for that.
			.frame(minWidth: SidePane.widths.lowerBound, maxWidth: width.wrappedValue, maxHeight: .infinity)
			.layoutPriority(1)
	}

	private var divider: some View {
		WidthDivider(width: width, range: SidePane.widths, edge: edge, label: "Sidebar width")
	}
}

/// The parts beside the pages.
enum SidePane: String {
	case people, conversations, fileInfo, boards

	static let widths = 200.0...400

	var usualWidth: Double {
		switch self {
		// The buttons for a user need more room.
		case .people: 280
		case .conversations, .fileInfo, .boards: 250
		}
	}
}

/// A line that can be dragged to change the width of what is beside it.
struct WidthDivider: View {
	private static let step = 20.0

	@Binding var width: Double
	let range: ClosedRange<Double>
	/// The side on which the part with this width is.
	var edge = HorizontalEdge.leading
	let label: LocalizedStringKey

	/// The width when the user began to drag.
	@State private var startWidth: Double?

	var body: some View {
		Divider()
			.overlay {
				Color.clear
					.frame(width: 9)
					.contentShape(.rect)
					.onContinuousHover { phase in
						switch phase {
						case .active: NSCursor.resizeLeftRight.set()
						case .ended: NSCursor.arrow.set()
						}
					}
					.gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
						.onChanged { drag in
							let start = startWidth ?? width

							startWidth = start
							width = (start + (edge == .leading ? 1 : -1) * drag.translation.width).clamped(to: range)
						}
						.onEnded { _ in startWidth = nil })
			}
			// The parts beside it would get the clicks next to the line.
			.zIndex(1)
			.accessibilityElement()
			.accessibilityLabel(label)
			.accessibilityValue(Text(width.rounded(), format: .number))
			.accessibilityAdjustableAction { direction in
				width = (width + (direction == .increment ? Self.step : -Self.step)).clamped(to: range)
			}
	}
}
