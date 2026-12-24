import SwiftUI

/// The first letter of a nick on a colour that belongs to the nick.
struct AvatarView: View {
	private static let colors = [0x1F66C1, 0xA84B1F, 0x2F7D4C, 0xB0285A, 0x7747B3, 0x8A6206].map(Color.init(rgb:))

	let nick: String
	let size: CGFloat

	var body: some View {
		Text(nick.prefix(1).uppercased())
			.font(.system(size: size * 0.43, weight: .semibold))
			.foregroundStyle(.white)
			.frame(width: size, height: size)
			.background(color, in: .circle)
			.accessibilityHidden(true)
	}

	private var color: Color {
		let sum = nick.unicodeScalars.reduce(0) { $0 + Int($1.value) }

		return Self.colors[sum % Self.colors.count]
	}
}

private extension Color {
	init(rgb: Int) {
		self.init(red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
	}
}
