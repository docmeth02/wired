import CoreGraphics
import Foundation
import ImageIO

/// Takes everything out of pictures that says more than how they look: the place, the time, the camera, comments, and
/// what else programs put into them. What is seen stays exactly as it is.
enum PictureDetails {
	/// Returns `nil` if this can't be done without encoding the picture again.
	static func removed(from file: PictureFile) -> Data? {
		switch file.kind {
		case .jpeg: jpeg(file.data)
		case .gif: gif(file.data)
		case .png: png(file.data)
		case .webp: webp(file.data)
		case .heic: nil
		}
	}

	/// The rotation in a file.
	private static func orientation(_ data: Data) -> UInt8? {
		(CGImageSourceCreateWithData(data as CFData, nil)?.properties[kCGImagePropertyOrientation] as? UInt8).flatMap { (2...8).contains($0) ? $0 : nil }
	}

	/// Keeps only the chunks that the picture needs. Of an animated one, that is the still image.
	private static func png(_ data: Data) -> Data? {
		// This is among the details, and few programs would find it if it was written again.
		guard orientation(data) == nil else { return nil }

		var reader = BlockReader(data)
		var result = Data(reader.next(8))

		while true {
			let header = reader.next(8), content = reader.next(header.prefix(4).reduce(0) { $0 << 8 | Int($1) } + 4)

			guard header.count == 8, content.count >= 4 else { return nil }

			let name = String(decoding: header.suffix(4), as: UTF8.self)

			if ["IHDR", "PLTE", "IDAT", "IEND", "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "cICP", "sBIT", "pHYs", "bKGD", "mDCV", "cLLI"].contains(name) {
				result += header
				result += content
			}

			// Behind the end, there can be anything.
			if name == "IEND" { return result }
		}
	}

	/// Keeps only the chunks that the picture and its animation need.
	private static func webp(_ data: Data) -> Data? {
		guard orientation(data) == nil, let chunks = webpChunks(data.dropFirst(12)) else { return nil }

		let length = UInt32(chunks.count + 4)

		return Data("RIFF".utf8) + (0..<4).map { UInt8(truncatingIfNeeded: length >> ($0 * 8)) } + Data("WEBP".utf8) + chunks
	}

	/// A frame of an animation has chunks of its own.
	private static func webpChunks(_ data: Data, inFrame isFrame: Bool = false) -> Data? {
		var reader = BlockReader(data)
		var chunks = Data()

		while case let header = reader.next(8), header.count == 8 {
			let name = String(decoding: header.prefix(4), as: UTF8.self)
			var length = header.suffix(4).reversed().reduce(0) { $0 << 8 | Int($1) }
			var content = reader.next(length + length % 2)

			guard content.count >= length else { return nil }

			if name == "VP8X", !content.isEmpty {
				// The file has no details and no unknown parts any more.
				content[content.startIndex] &= 0b0011_0010
			}

			if name == "ANMF", !isFrame {
				guard length >= 16, let frame = webpChunks(content.prefix(length).dropFirst(16), inFrame: true) else { return nil }

				content = content.prefix(16) + frame
				length = content.count
			}

			if (isFrame ? ["VP8 ", "VP8L", "ALPH"] : ["VP8 ", "VP8L", "VP8X", "ALPH", "ANIM", "ANMF", "ICCP"]).contains(name) {
				chunks += header.prefix(4)
				chunks += (0..<4).map { UInt8(truncatingIfNeeded: length >> ($0 * 8)) }
				chunks += content
			}
		}

		return chunks
	}

	/// Keeps only the segments that the picture needs. The rotation is among those with the details, so it is written again.
	private static func jpeg(_ data: Data) -> Data? {
		var reader = BlockReader(data)
		var result = Data()

		guard reader.next(2).elementsEqual([0xFF, 0xD8]) else { return nil }

		result += [0xFF, 0xD8]

		if let orientation = orientation(data) {
			result += jpegRotation(orientation)
		}

		while true {
			guard reader.next(1).first == 0xFF else { return nil }

			var marker = reader.next(1).first

			// Any number of these can be before a marker.
			while marker == 0xFF {
				marker = reader.next(1).first
			}

			switch marker {
			case nil: return nil
			// The end. Behind it, there can be other pictures and anything else.
			case 0xD9?: return result + [0xFF, 0xD9]
			// These have no length and no content, and mean nothing here.
			case let marker? where marker == 0x01 || (0xD0...0xD7).contains(marker): continue
			case let marker?:
				let length = reader.next(2)

				guard length.count == 2 else { return nil }

				let count = Int(length[length.startIndex]) << 8 | Int(length[length.startIndex + 1])
				let content = reader.next(count - 2)

				guard count >= 2, content.count == count - 2 else { return nil }

				if marker == 0xE0, content.starts(with: "JFIF".utf8), content.count >= 14 {
					// The resolution stays. A small picture behind it can show what was cut off since then.
					result += [0xFF, marker, 0, 16]
					result += content.prefix(12)
					result += [0, 0]
				} else if marker == 0xEE, content.starts(with: "Adobe".utf8), content.count >= 12 {
					// Tells how the colours are stored.
					result += [0xFF, marker, 0, 14]
					result += content.prefix(12)
				} else if isNeeded(marker, content) {
					result += [0xFF, marker]
					result += length
					result += content
				}

				if marker == 0xDA {
					result += reader.jpegScan()
				}
			}
		}
	}

	private static func isNeeded(_ marker: UInt8, _ content: Data) -> Bool {
		switch marker {
		// The colour profile. The other ones are for more pictures in the file.
		case 0xE2: content.starts(with: "ICC_PROFILE".utf8)
		// Those that the compressed picture consists of.
		case 0xC0...0xC7, 0xC9...0xCF, 0xDA...0xDF: true
		default: false
		}
	}

	/// A segment that has nothing but the rotation.
	private static func jpegRotation(_ orientation: UInt8) -> Data {
		let content = Data("Exif\0\0MM".utf8) + [0, 42, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, orientation, 0, 0, 0, 0, 0, 0]

		return Data([0xFF, 0xE1, 0, UInt8(content.count + 2)]) + content
	}

	/// Leaves out comments, and extensions of programs except the one that repeats an animation.
	private static func gif(_ data: Data) -> Data? {
		var reader = BlockReader(data)
		var result = Data()
		let header = reader.next(13)

		guard header.count == 13 else { return nil }

		result += header
		result += reader.next(colorTableLength(header[header.startIndex + 10]))

		while let kind = reader.next(1).first {
			switch kind {
			case 0x2C:
				let descriptor = reader.next(9)

				guard descriptor.count == 9 else { return nil }

				result += [kind]
				result += descriptor
				result += reader.next(colorTableLength(descriptor[descriptor.startIndex + 8]) + 1)
				result += reader.gifBlocks()

			case 0x21:
				let label = reader.next(1), blocks = reader.gifBlocks()
				let isRepetition = label.first == 0xFF && ["NETSCAPE2.0", "ANIMEXTS1.0"].contains { blocks.dropFirst().starts(with: $0.utf8) }
				// More than these bytes have no meaning.
				let length = label.first == 0xF9 ? 5 : isRepetition ? 16 : 0

				if length > 0, blocks.count > length {
					result += [kind]
					result += label
					result += blocks.prefix(length)
					result += [0]
				}

			case 0x3B: return result + [kind]
			default: return nil
			}
		}

		// Some files lack the end, and are shown anyway.
		return result + [0x3B]
	}

	private static func colorTableLength(_ flags: UInt8) -> Int {
		flags & 0x80 == 0 ? 0 : 3 << (Int(flags & 7) + 1)
	}
}

/// Reads parts of a file. After its end, they are shorter than wanted or empty.
private struct BlockReader {
	private var rest: Data

	init(_ data: Data) {
		rest = data
	}

	mutating func next(_ count: Int) -> Data {
		let part = rest.prefix(max(count, 0))

		rest = rest.dropFirst(part.count)

		return part
	}

	/// Compressed data up to the next marker. In it, a zero follows each byte that could be mistaken for one.
	mutating func jpegScan() -> Data {
		var end = rest.startIndex

		while let index = rest[end...].firstIndex(of: 0xFF) {
			// Any number of these can be before a marker.
			if index + 1 < rest.endIndex, rest[index + 1] == 0xFF {
				end = index + 1
				continue
			}

			guard index + 1 < rest.endIndex, rest[index + 1] == 0 || (0xD0...0xD7).contains(rest[index + 1]) else {
				return next(index - rest.startIndex)
			}

			end = index + 2
		}

		return next(rest.count)
	}

	/// Blocks that each begin with their length, with the empty one at their end.
	mutating func gifBlocks() -> Data {
		var end = rest.startIndex

		while end < rest.endIndex, rest[end] > 0 {
			end = min(end + Int(rest[end]) + 1, rest.endIndex)
		}

		return next(end - rest.startIndex + 1)
	}
}
