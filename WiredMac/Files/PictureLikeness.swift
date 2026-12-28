import CoreGraphics

extension PictureDimensions {
	/// Whether the other picture can be this one in another size, with both sides rounded.
	func hasProportions(of other: PictureDimensions) -> Bool {
		abs(width * other.height - height * other.width) <= width + height
	}
}

extension CGImage {
	/// How many fields each side has when images are compared.
	private static let likenessSide = 16
	/// How far the colours may be apart, from 0 to 255, on average and in each field. Other colour spaces, formats and sizes make up to
	/// 8 and 55, and different pictures at least 27.
	private static let maximumMeanDifference = 12, maximumDifference = 64

	/// Whether both show the same, also if a program has converted one of them.
	func resembles(_ other: CGImage) -> Bool {
		// What is transparent in one of them can have been filled in the other: with white by programs, or with black by the system, where
		// the first frame of an animation is smaller than the whole.
		[1, 0].contains { brightness in
			guard let fields = fields(on: brightness), let others = other.fields(on: brightness) else { return false }

			let differences = zip(fields, others).map { field, other in zip(field, other).map { abs(Int($0) - Int($1)) }.reduce(0, +) / field.count }

			return differences.reduce(0, +) <= Self.maximumMeanDifference * differences.count && differences.allSatisfy { $0 <= Self.maximumDifference }
		}
	}

	/// The colours of a small version, on a grey with this brightness.
	private func fields(on brightness: Double) -> [[UInt8]]? {
		let side = Self.likenessSide, area = CGRect(x: 0, y: 0, width: side, height: side)
		var bytes = [UInt8](repeating: 0, count: side * side * 4)

		let isDrawn = bytes.withUnsafeMutableBytes { buffer in
			guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
				bytesPerRow: side * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }

			context.setFillColor(CGColor(srgbRed: brightness, green: brightness, blue: brightness, alpha: 1))
			context.fill(area)
			context.interpolationQuality = .high
			context.draw(self, in: area)

			return true
		}

		return isDrawn ? stride(from: 0, to: bytes.count, by: 4).map { Array(bytes[$0..<$0 + 3]) } : nil
	}
}
