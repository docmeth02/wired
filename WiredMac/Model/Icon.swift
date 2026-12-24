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

	/// Makes the picture of the user from any image file, small enough for all servers.
	static func data(from url: URL) -> Data? {
		let data = NSMutableData()

		guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
			let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
				kCGImageSourceCreateThumbnailFromImageAlways: true,
				kCGImageSourceCreateThumbnailWithTransform: true,
				kCGImageSourceThumbnailMaxPixelSize: decodedPixels,
			] as CFDictionary),
			let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }

		CGImageDestinationAddImage(destination, image, nil)

		return CGImageDestinationFinalize(destination) ? data as Data : nil
	}
}
