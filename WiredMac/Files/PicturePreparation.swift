import CoreGraphics
import Foundation
import ImageIO

/// How the pictures of the user are changed before others get them.
struct PicturePreparation: Equatable, Sendable {
	/// The longest side of a picture that is not sent as it is. It is enough for most screens.
	static let usualSide = 2560
	private static let photoQuality = 0.85
	/// For what nobody wanted to change.
	private static let originalQuality = 0.95

	/// Whether the picture keeps its size and format.
	var keepsOriginal = false
	/// Whether what the picture says about the place, the time and the camera is taken out, and its name replaced.
	var removesDetails = true
	/// The most bytes that the server takes.
	var maximumBytes: Int

	/// The name that is sent, to which the extension for the format is added.
	func name(for original: String) -> String {
		removesDetails ? Picture.Kind.neutralName : original
	}

	/// Whether the picture would be another one if the original is not kept.
	func changes(_ file: PictureFile) -> Bool {
		guard file.kind != .gif else { return false }

		return file.kind == .heic || max(file.dimensions.width, file.dimensions.height) > Self.usualSide || file.data.count > maximumBytes
	}

	/// Returns what is sent. This takes some time, and ends early if the task is cancelled.
	func file(from original: PictureFile) throws -> PictureFile {
		guard !keepsOriginal, changes(original) else {
			let data = try removesDetails ? withoutDetails(original) : original.data

			guard data.count <= maximumBytes else { throw PictureError.tooLarge(maximumBytes) }

			return try PictureFile(data)
		}

		let details = removesDetails ? [:] : original.details
		var side = Self.usualSide

		while side >= 640 {
			try Task.checkCancellation()

			let image = try original.image(maximumSide: side)
			let isTransparent = image.isTransparent, isPhoto = [.jpeg, .heic].contains(original.kind) && !isTransparent

			// A photo in another format would only be larger, and a drawing worse as a photo.
			for data in [isPhoto ? nil : image.file(as: .png, details: details), isTransparent ? nil : image.file(as: .jpeg, quality: Self.photoQuality, details: details)] {
				if let data, data.count <= maximumBytes { return try PictureFile(data) }
			}

			side = side * 2 / 3
		}

		throw PictureError.tooLarge(maximumBytes)
	}

	private func withoutDetails(_ original: PictureFile) throws(PictureError) -> Data {
		if let data = PictureDetails.removed(from: original) {
			return data
		}

		let image = try original.image(maximumSide: max(original.dimensions.width, original.dimensions.height))
		let isPhoto = original.kind == .jpeg || original.kind == .heic || original.kind == .webp && !image.isTransparent
		let data = original.kind == .heic ? image.file(as: .heic, quality: Self.originalQuality) : nil

		guard let data = data ?? image.file(as: isPhoto ? .jpeg : .png, quality: Self.originalQuality) else { throw .unreadable }

		return data
	}
}

extension PictureFile {
	/// Reads a picture of the user, which can also have a format that no server takes. That is turned into another one. It may have
	/// any size, as a TIFF with all frames of an animation, of which only the first is decoded.
	init(converting data: Data) throws(PictureError) {
		if Picture.Kind(content: data) != nil {
			try self.init(data)

			return
		}

		guard let source = CGImageSourceCreateWithData(data as CFData, nil), let dimensions = source.dimensions else { throw .unreadable }
		guard dimensions.isAllowed else { throw .tooManyPixels }
		guard let png = source.image(maximumSide: max(dimensions.width, dimensions.height))?.file(as: .png, details: source.details) else { throw .unreadable }

		try self.init(png)
	}

	init(contentsOf url: URL) throws {
		let file = try LocalFile(reading: url)
		var rest = try Int(clamping: file.size)

		guard rest <= Self.maximumBytes else { throw PictureError.tooLarge(Self.maximumBytes) }

		var data = Data(capacity: rest)

		while rest > 0 {
			let part = try file.read(atMost: rest)

			data += part
			rest -= part.count
		}

		try self.init(converting: data)
	}
}

private extension CGImage {
	/// Whether something can be seen through it. Many files only say so.
	var isTransparent: Bool {
		guard ![.none, .noneSkipFirst, .noneSkipLast].contains(alphaInfo) else { return false }

		let side = 256
		var bytes = [UInt8](repeating: 0, count: side * side)

		return bytes.withUnsafeMutableBytes { buffer in
			guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
				space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return true }

			context.draw(self, in: CGRect(x: 0, y: 0, width: side, height: side))

			return buffer.contains { $0 < 250 }
		}
	}
}
