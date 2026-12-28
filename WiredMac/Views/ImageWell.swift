import SwiftUI

// Shared with Wired Classic Server, so it must not use the model.

/// Takes an image that is dropped or pasted on it, and removes it with the Delete key.
struct ImageWell: NSViewRepresentable {
	let image: NSImage?
	let change: (NSImage?) -> Void

	@MainActor
	final class Coordinator: NSObject {
		var change: (NSImage?) -> Void = { _ in }

		@objc func imageChanged(_ view: NSImageView) {
			change(view.image)
		}
	}

	func makeCoordinator() -> Coordinator {
		Coordinator()
	}

	func makeNSView(context: Context) -> NSImageView {
		let view = NSImageView()

		view.isEditable = true
		view.imageFrameStyle = .grayBezel
		view.imageScaling = .scaleProportionallyDown
		view.target = context.coordinator
		view.action = #selector(Coordinator.imageChanged)
		// VoiceOver sees the cell, not the view.
		view.cell?.setAccessibilityLabel(String(localized: "Banner"))
		view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		return view
	}

	func updateNSView(_ view: NSImageView, context: Context) {
		context.coordinator.change = change
		view.image = image
	}
}

extension NSImage {
	private static let bannerSize = NSSize(width: 200, height: 32)

	/// In the size in which clients show a banner; smaller images stay as they are.
	var scaledToBanner: NSImage {
		let target = Self.bannerSize
		let scale = min(target.width / size.width, target.height / size.height)

		guard scale < 1, let representation = representations.first else { return self }

		let scaled = NSSize(width: size.width * scale, height: size.height * scale)

		return NSImage(size: target, flipped: false) { _ in
			representation.draw(in: NSRect(x: (target.width - scaled.width) / 2, y: (target.height - scaled.height) / 2,
				width: scaled.width, height: scaled.height))
		}
	}
}
