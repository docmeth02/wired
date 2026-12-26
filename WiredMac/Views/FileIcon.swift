import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The picture that the Finder has for a file of this type.
struct FileIcon: View {
	private let image: NSImage
	private let size: CGFloat

	init(_ image: NSImage, size: CGFloat) {
		self.image = image
		self.size = size
	}

	var body: some View {
		Image(nsImage: image)
			.resizable()
			.frame(width: size, height: size)
			.accessibilityHidden(true)
	}
}

@MainActor
extension NSImage {
	private static var fileIcons: [UTType: NSImage] = [:]
	private static let uploadsIcon = folderIcon(badge: "plus")
	private static let dropBoxIcon = folderIcon(badge: "tray.fill")

	/// The icon for a kind of file, and for the type that its name tells.
	static func icon(for kind: RemoteFile.Kind, path: String) -> NSImage {
		switch kind {
		case .file: icon(for: UTType(filenameExtension: (path as NSString).pathExtension.lowercased(), conformingTo: .data) ?? .data)
		case .folder: icon(for: .folder)
		case .uploads: uploadsIcon
		case .dropBox: dropBoxIcon
		}
	}

	/// The system is slow to find icons.
	private static func icon(for type: UTType) -> NSImage {
		if let icon = fileIcons[type] { return icon }

		let icon = NSWorkspace.shared.icon(for: type)

		fileIcons[type] = icon

		return icon
	}

	/// The icon of a folder with a symbol in a corner.
	private static func folderIcon(badge name: String) -> NSImage {
		let folder = icon(for: .folder)
		let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
			.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 32, weight: .bold).applying(.init(paletteColors: [.white])))

		return NSImage(size: NSSize(width: 32, height: 32), flipped: false) { bounds in
			let badge = NSRect(x: bounds.width * 0.48, y: 0, width: bounds.width * 0.52, height: bounds.height * 0.52)

			folder.draw(in: bounds)
			NSColor.white.setFill()
			NSBezierPath(ovalIn: badge).fill()
			NSColor.systemGray.setFill()
			NSBezierPath(ovalIn: badge.insetBy(dx: bounds.width * 0.03, dy: bounds.width * 0.03)).fill()

			if let symbol {
				let scale = badge.width * 0.56 / max(symbol.size.width, symbol.size.height)
				let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)

				symbol.draw(in: NSRect(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2, width: size.width, height: size.height))
			}

			return true
		}
	}
}
