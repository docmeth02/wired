import CoreGraphics
import Foundation
import ImageIO

extension PictureDimensions {
	/// Whether the other picture can be this one in another size, with both sides rounded.
	func hasProportions(of other: PictureDimensions) -> Bool {
		abs(width * other.height - height * other.width) < max(width, height)
	}
}

extension PictureFile {
	/// How large the later frames are decoded on their longer side, as only some colours of each are compared.
	private static let comparedSide = 128

	/// Whether the picture is a frame of this animation. Most browsers copy the first one, but Firefox on Windows the one that was
	/// seen at that moment. `image` is the first frame, as the system decodes it.
	func shows(_ still: CGImage, decodedAs image: CGImage) -> Bool {
		guard !(firstFrame.flatMap(image.showing) ?? image).resembles(still) else { return true }
		guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return false }

		// A long animation takes some time, and the user can have taken back the picture.
		return (1..<max(frameCount, 1)).contains { index in
			!Task.isCancelled && source.image(index, maximumSide: Self.comparedSide)?.resembles(still) == true
		}
	}

	/// The part of an animation that its first frame has, from 0 to 1, or `nil` if that is everything. Browsers leave the rest
	/// transparent, but the system makes it black.
	private var firstFrame: CGRect? {
		data.withUnsafeBytes { bytes in
			func number(at position: Int) -> Int { Int(bytes[position]) | Int(bytes[position + 1]) << 8 }

			guard kind == .gif, bytes.count > 13 else { return nil }

			let whole = CGRect(x: 0, y: 0, width: 1, height: 1), width = Double(dimensions.width), height = Double(dimensions.height)
			// After the header and the colours for all frames.
			var position = 13 + (bytes[10] & 0x80 == 0 ? 0 : 6 << (bytes[10] & 7))

			while position + 9 <= bytes.count {
				switch bytes[position] {
				case 0x21:
					position += 2

					while position < bytes.count, bytes[position] > 0 { position += Int(bytes[position]) + 1 }

					position += 1
				case 0x2C:
					let frame = CGRect(x: Double(number(at: position + 1)) / width, y: Double(number(at: position + 3)) / height,
						width: Double(number(at: position + 5)) / width, height: Double(number(at: position + 7)) / height)

					return frame.contains(whole) ? nil : frame
				default:
					return nil
				}
			}

			return nil
		}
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
		// Programs can have filled what is transparent, with white or black. Then something must be seen there, which black on black is not.
		let matches = [1, 0].compactMap { brightness -> (isSame: Bool, isEmpty: Bool)? in
			guard let fields = fields(on: brightness), let others = other.fields(on: brightness) else { return nil }

			let differences = zip(fields, others).map(Self.difference)

			return (differences.reduce(0, +) <= Self.maximumMeanDifference * differences.count && differences.allSatisfy { $0 <= Self.maximumDifference },
				fields.allSatisfy { Self.difference($0, fields[0]) <= Self.maximumDifference })
		}

		return !matches.isEmpty && matches.allSatisfy(\.isSame) || matches.contains { $0.isSame && !$0.isEmpty }
	}

	/// Only this part of the image, from 0 to 1 and from the top, with nothing around.
	fileprivate func showing(_ part: CGRect) -> CGImage? {
		guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
			space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

		context.scaleBy(x: CGFloat(width), y: CGFloat(height))
		context.clip(to: CGRect(x: part.minX, y: 1 - part.maxY, width: part.width, height: part.height))
		context.draw(self, in: CGRect(x: 0, y: 0, width: 1, height: 1))

		return context.makeImage()
	}

	private static func difference(_ field: [UInt8], _ other: [UInt8]) -> Int {
		zip(field, other).map { abs(Int($0) - Int($1)) }.reduce(0, +) / field.count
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
