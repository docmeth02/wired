import AppKit

extension TextColor {
	/// A shade of the color that can be read on a background. The bright colors stand out less from white and more from black, so
	/// that they are lighter than the others on both.
	func shade(on background: NSColor) -> NSColor {
		NSColor(name: nil) { appearance in
			var background = background

			appearance.performAsCurrentDrawingAppearance {
				background = background.usingColorSpace(.sRGB) ?? .white
			}

			return shade(on: LinearColor(background)).color
		}
	}

	private func shade(on background: LinearColor) -> LinearColor {
		let light = LinearColor(red: 1, green: 1, blue: 1), dark = LinearColor(red: 0, green: 0, blue: 0)
		let isDark = light.contrast(to: background) > dark.contrast(to: background)
		let room = (isDark ? light : dark).contrast(to: background)
		// White has to differ from bright white also where there is less room, as in a dark window of macOS 14.
		let wanted = isDark && self == .white ? min(contrasts.onDark, max(0.8 * room, 4.6)) : isDark ? contrasts.onDark : contrasts.onLight
		let contrast = min(wanted, room)
		let luminance = isDark ? contrast * (background.luminance + 0.05) - 0.05 : (background.luminance + 0.05) / contrast - 0.05

		return hue.withLuminance(luminance)
	}

	private var hue: LinearColor {
		switch self {
		case .black, .white, .brightBlack, .brightWhite: LinearColor(red: 1, green: 1, blue: 1)
		case .red, .brightRed: LinearColor(red: 1, green: 0.03, blue: 0.02)
		case .green, .brightGreen: LinearColor(red: 0.02, green: 1, blue: 0.06)
		case .yellow, .brightYellow: LinearColor(red: 1, green: 0.6, blue: 0)
		case .blue, .brightBlue: LinearColor(red: 0.03, green: 0.12, blue: 1)
		case .magenta, .brightMagenta: LinearColor(red: 0.9, green: 0.03, blue: 0.8)
		case .cyan, .brightCyan: LinearColor(red: 0, green: 0.75, blue: 0.9)
		}
	}

	/// How much the shade stands out from the background. Less than 4.5 is hard to read.
	private var contrasts: (onLight: Double, onDark: Double) {
		switch self {
		case .black: (21, 4.6)
		case .brightBlack: (8.5, 6.5)
		case .white: (6, 13)
		case .brightWhite: (4.6, 21)
		case .red, .green, .yellow, .blue, .magenta, .cyan: (7.5, 4.8)
		case .brightRed, .brightGreen, .brightYellow, .brightBlue, .brightMagenta, .brightCyan: (4.6, 8.5)
		}
	}
}

/// A color whose components are proportional to the amount of light.
struct LinearColor {
	var red: Double
	var green: Double
	var blue: Double

	init(red: Double, green: Double, blue: Double) {
		(self.red, self.green, self.blue) = (red, green, blue)
	}

	/// The color has to be one in sRGB.
	init(_ color: NSColor) {
		func light(_ value: Double) -> Double {
			value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
		}

		self.init(red: light(color.redComponent), green: light(color.greenComponent), blue: light(color.blueComponent))
	}

	var color: NSColor {
		func value(_ light: Double) -> Double {
			let light = light.clamped(to: 0...1)

			return light <= 0.0031308 ? light * 12.92 : 1.055 * pow(light, 1 / 2.4) - 0.055
		}

		return NSColor(srgbRed: value(red), green: value(green), blue: value(blue), alpha: 1)
	}

	var luminance: Double {
		0.2126 * red + 0.7152 * green + 0.0722 * blue
	}

	func contrast(to other: Self) -> Double {
		let values = [luminance, other.luminance]

		return ((values.max() ?? 0) + 0.05) / ((values.min() ?? 0) + 0.05)
	}

	/// The same color with another luminance, mixed with black or white.
	func withLuminance(_ target: Double) -> Self {
		if target <= luminance {
			let share = target / luminance

			return Self(red: red * share, green: green * share, blue: blue * share)
		}

		let share = (target - luminance) / (1 - luminance)

		return Self(red: red + (1 - red) * share, green: green + (1 - green) * share, blue: blue + (1 - blue) * share)
	}
}
