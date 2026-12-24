import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The picture of a user, which comes from others and is therefore checked before it is decoded.
struct Icon: Equatable, Sendable {
	private static let types: Set<UTType> = [.png, .jpeg, .gif, .tiff, .bmp, .ico]
	private static let maximumBytes = 256 * 1024
	private static let maximumPixels = 256
	private static let decodedPixels = 64

	let image: CGImage

	/// Returns `nil` for everything but a small picture in a usual format.
	init?(_ data: Data) {
		guard data.count <= Self.maximumBytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
			let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), Self.types.contains(type),
			let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
			let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...Self.maximumPixels).contains(width),
			let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...Self.maximumPixels).contains(height),
			let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
				kCGImageSourceCreateThumbnailFromImageAlways: true,
				kCGImageSourceThumbnailMaxPixelSize: Self.decodedPixels,
			] as CFDictionary) else { return nil }

		self.image = image
	}
}
