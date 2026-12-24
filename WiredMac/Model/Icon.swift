import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The picture of a user, which comes from others and is therefore checked before it is decoded.
struct Icon: Equatable, Sendable {
	private static let maximumBytes = 256 * 1024
	private static let maximumPixels = 256
	private static let decodedPixels = 64

	// Limits for the file that the user chooses, which can be a photo.
	private static let maximumFileBytes = 100_000_000
	private static let maximumFilePixels = 100_000_000

	let image: CGImage

	/// Returns `nil` for everything but a small picture in a usual format.
	init?(_ data: Data) {
		guard data.count <= Self.maximumBytes,
			let image = CGImage.checked(data, maximumPixels: Self.maximumPixels, decodedPixels: Self.decodedPixels) else { return nil }

		self.image = image
	}

	/// Makes the picture of the user from any image file, small enough for all servers.
	static func data(from url: URL) async -> Data? {
		try? await runInThread { read(url) }
	}

	private static func read(_ url: URL) -> Data? {
		let data = NSMutableData()

		guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true,
			let size = values.fileSize, size <= maximumFileBytes,
			let source = CGImageSourceCreateWithURL(url as CFURL, nil),
			let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
			let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...maximumFilePixels).contains(width),
			let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...maximumFilePixels / width).contains(height),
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

extension CGImage {
	private static let usualTypes: Set<UTType> = [.png, .jpeg, .gif, .tiff, .bmp, .ico]

	/// Decodes a picture from a server only if it has a usual format and size.
	static func checked(_ data: Data, maximumPixels: Int, decodedPixels: Int) -> CGImage? {
		guard let source = CGImageSourceCreateWithData(data as CFData, nil),
			let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), usualTypes.contains(type),
			let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
			let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...maximumPixels).contains(width),
			let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...maximumPixels).contains(height) else { return nil }

		return CGImageSourceCreateThumbnailAtIndex(source, 0, [
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceThumbnailMaxPixelSize: decodedPixels,
		] as CFDictionary)
	}
}
