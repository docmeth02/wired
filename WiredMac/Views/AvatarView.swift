import SwiftUI

/// The picture of a user, or the first letter of the nick on a colour that belongs to it.
struct AvatarView: View {
	let nick: String
	var icon: Icon?
	let size: CGFloat

	var body: some View {
		Group {
			if let icon {
				Image(decorative: icon.image, scale: 1)
					.resizable()
					.scaledToFit()
					.clipShape(shape)
			} else {
				Text(Avatar.letter(of: nick))
					.font(.system(size: size * Avatar.letterSize, weight: .semibold))
					.foregroundStyle(.white)
					.frame(width: size, height: size)
					.background(Color(nsColor: Avatar.color(of: nick)), in: shape)
			}
		}
		.frame(width: size, height: size)
		.accessibilityHidden(true)
	}

	private var shape: some Shape {
		RoundedRectangle(cornerRadius: size * Avatar.cornerRadius, style: .circular)
	}
}

enum Avatar {
	private static let colors = colors([0x1F66C1, 0xA84B1F, 0x2F7D4C, 0xB0285A, 0x7747B3, 0x8A6206])
	/// The same colors for text on a dark background.
	private static let lightColors = colors([0x6CA8FF, 0xF0905F, 0x68C68A, 0xF47FA6, 0xB79AF7, 0xD9AE4E])

	private static func colors(_ values: [Int]) -> [NSColor] {
		values.map { rgb in
			NSColor(srgbRed: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255, alpha: 1)
		}
	}

	/// The size of the letter in relation to that of the picture.
	static let letterSize = 0.43
	/// The radius of the corners in relation to the size.
	static let cornerRadius = 0.22

	static func letter(of nick: String) -> String {
		nick.prefix(1).uppercased()
	}

	static func color(of nick: String) -> NSColor {
		colors[index(of: nick)]
	}

	private static func index(of nick: String) -> Int {
		nick.unicodeScalars.reduce(0) { $0 + Int($1.value) } % colors.count
	}

	/// The same color for the nick itself, which must be readable on the background of a text.
	static func textColor(of nick: String) -> NSColor {
		let index = index(of: nick)

		return NSColor(name: nil) { appearance in
			(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? lightColors : colors)[index]
		}
	}

	/// Draws the same as `AvatarView` in a flipped view.
	@MainActor
	static func draw(nick: String, icon: Icon?, in rect: NSRect) {
		func path(_ frame: NSRect) -> NSBezierPath {
			NSBezierPath(roundedRect: frame, xRadius: rect.height * cornerRadius, yRadius: rect.height * cornerRadius)
		}

		if let icon {
			let scale = min(rect.width / Double(icon.image.width), rect.height / Double(icon.image.height))
			let size = NSSize(width: Double(icon.image.width) * scale, height: Double(icon.image.height) * scale)
			let frame = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)

			NSGraphicsContext.saveGraphicsState()
			path(frame).addClip()
			NSImage(cgImage: icon.image, size: size)
				.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
			NSGraphicsContext.restoreGraphicsState()
		} else {
			color(of: nick).setFill()
			path(rect).fill()

			let letter = NSAttributedString(string: letter(of: nick), attributes: [
				.font: NSFont.systemFont(ofSize: rect.height * letterSize, weight: .semibold),
				.foregroundColor: NSColor.white,
			])
			let size = letter.size()

			letter.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
		}
	}
}
