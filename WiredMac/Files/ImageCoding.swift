import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The width and height of a picture in pixels.
struct PictureDimensions: Hashable, Sendable {
	private static let maximumSide = 16_384
	private static let maximumPixels = 100_000_000

	var width: Int
	var height: Int

	/// Can't fail with any numbers of a server.
	var pixelCount: Int {
		let (count, isTooLarge) = width.multipliedReportingOverflow(by: height)

		return isTooLarge ? .max : count
	}

	/// Whether a server takes a picture like this. Larger ones could fill the memory.
	var isAllowed: Bool {
		(1...Self.maximumSide).contains(width) && (1...Self.maximumSide).contains(height) && pixelCount <= Self.maximumPixels
	}
}

extension CGImageSource {
	var properties: [CFString: Any] {
		CGImageSourceCopyPropertiesAtIndex(self, 0, nil) as? [CFString: Any] ?? [:]
	}

	/// What the file says about the place, the time and the camera, for another file with the same picture.
	var details: [CFString: Any] {
		var details = properties.filter { [kCGImagePropertyGPSDictionary, kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary].contains($0.key) }

		// Images are decoded in the way that they have to be seen, and so this is done.
		if var values = details[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
			values[kCGImagePropertyTIFFOrientation] = nil
			details[kCGImagePropertyTIFFDictionary] = values
		}

		return details
	}

	/// What the header says, before anything is decoded.
	var dimensions: PictureDimensions? {
		let properties = properties

		guard let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }

		return PictureDimensions(width: width, height: height)
	}

	/// Decodes an image that is not larger than this on any side, turned as it has to be seen.
	func image(_ index: Int = 0, maximumSide: Int) -> CGImage? {
		CGImageSourceCreateThumbnailAtIndex(self, index, [
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceShouldCacheImmediately: true,
			kCGImageSourceShouldCache: false,
			kCGImageSourceThumbnailMaxPixelSize: maximumSide,
		] as CFDictionary)
	}
}

extension CGImage {
	/// The file of this image, with nothing that says more about it except for `details`. Returns `nil` if the system can't
	/// write this format.
	func file(as type: UTType, quality: Double = 1, details: [CFString: Any] = [:]) -> Data? {
		let data = NSMutableData()

		guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }

		CGImageDestinationAddImage(destination, self, details.merging([kCGImageDestinationLossyCompressionQuality: quality]) { $1 } as CFDictionary)

		return CGImageDestinationFinalize(destination) ? data as Data : nil
	}
}
