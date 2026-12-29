import AppKit

extension NSImage {
	/// A PNG for the server. One with the pixels of a Retina display can be too large.
	func bannerData(maximumBytes: Int) -> Data? {
		let image = scaledToBanner

		guard let data = image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:]) else { return nil }

		if data.count <= maximumBytes { return data }

		guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width), pixelsHigh: Int(image.size.height),
			bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
			let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

		NSGraphicsContext.saveGraphicsState()
		NSGraphicsContext.current = context
		image.draw(in: NSRect(origin: .zero, size: image.size))
		NSGraphicsContext.restoreGraphicsState()

		return bitmap.representation(using: .png, properties: [:]).flatMap { $0.count <= maximumBytes ? $0 : nil }
	}
}
