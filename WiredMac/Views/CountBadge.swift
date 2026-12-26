import SwiftUI

/// The number of things that the user has not seen.
struct CountBadge: View {
	let count: Int

	@Environment(\.backgroundProminence) private var prominence

	var body: some View {
		Text(count, format: .number)
			.font(.caption.weight(.semibold))
			.monospacedDigit()
			.foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.white))
			.padding(.horizontal, 6)
			.padding(.vertical, 1)
			.background(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.tint), in: .capsule)
	}

	/// Whether the row is selected, which has the color of the badge.
	private var isSelected: Bool { prominence == .increased }
}
