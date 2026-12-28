import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import WiredMacKit

extension PictureDraft {
	/// For tests in which nothing comes from the web.
	func add(_ sources: [Source], maximumCount: Int) {
		add(sources, maximumCount: maximumCount, maximumBytes: PictureFile.maximumBytes)
	}
}

/// Pictures for the tests, and what a file says.
enum TestPicture {
	/// Half red and half blue, so that it can be seen when it is turned.
	static func image(width: Int, height: Int, isTransparent: Bool = false, isNoise: Bool = false) throws -> CGImage {
		let alpha: CGImageAlphaInfo = isTransparent ? .premultipliedLast : .noneSkipLast
		let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
			space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: alpha.rawValue))

		if isNoise {
			let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
			var state: UInt32 = 1

			for index in 0..<context.bytesPerRow * height {
				state = state &* 1_664_525 &+ 1_013_904_223
				bytes[index] = UInt8(state >> 24)
			}
		} else {
			context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
			context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
			context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: isTransparent ? 0.5 : 1))
			context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
		}

		return try XCTUnwrap(context.makeImage())
	}

	/// A file as a camera makes it, with a place, a time and a name, and perhaps turned.
	static func photo(_ type: UTType = .jpeg, width: Int = 80, height: Int = 60, orientation: Int = 1, isNoise: Bool = false, isTransparent: Bool = false) throws -> Data {
		let data = NSMutableData()
		let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))

		CGImageDestinationAddImage(destination, try image(width: width, height: height, isTransparent: isTransparent, isNoise: isNoise), [
			kCGImagePropertyOrientation: orientation,
			kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 53.5, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 9.9,
				kCGImagePropertyGPSLongitudeRef: "E"],
			kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05", kCGImagePropertyExifUserComment: "Secret harbor"],
			kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Secret camera", kCGImagePropertyTIFFArtist: "Secret name"],
		] as CFDictionary)
		XCTAssertTrue(CGImageDestinationFinalize(destination))

		return data as Data
	}

	/// An animation of one or more colours, with these delays in hundredths of a second.
	/// The first frame can be only a part of it, with nothing around.
	static func animation(width: Int = 60, height: Int = 40, delays: [UInt8] = [10, 20, 30], first: (x: Int, y: Int, width: Int, height: Int)? = nil) -> Data {
		func word(_ value: Int) -> [UInt8] { [UInt8(value & 255), UInt8(value >> 8)] }

		var data = Data("GIF89a".utf8)

		data += word(width) + word(height) + [0x91, 0, 0, 255, 0, 0, 0, 0, 255, 0, 160, 0, 240, 240, 240]
		data += Data([0x21, 0xFF, 11]) + Data("NETSCAPE2.0".utf8) + [3, 1, 0, 0, 0]

		for (index, delay) in delays.enumerated() {
			let whole = (x: 0, y: 0, width: width, height: height), area = index == 0 ? first ?? whole : whole

			data += [0x21, 0xF9, 4, 0, delay, 0, 0, 0, 0x2C]
			data += [area.x, area.y, area.width, area.height].flatMap(word)
			data += [0, 2]

			// A code that clears the table comes before each pixel, so that all codes have three bits.
			var bits = 0, count = 0, bytes: [UInt8] = []

			func add(_ code: Int) {
				bits |= code << count
				count += 3

				while count >= 8 {
					bytes.append(UInt8(bits & 255))
					(bits, count) = (bits >> 8, count - 8)
				}
			}

			for _ in 0..<area.width * area.height {
				add(4)
				add(index % 4)
			}

			add(5)

			if count > 0 {
				bytes.append(UInt8(bits & 255))
			}

			for start in stride(from: 0, to: bytes.count, by: 255) {
				let block = bytes[start..<min(start + 255, bytes.count)]

				data += [UInt8(block.count)] + block
			}

			data.append(0)
		}

		data.append(0x3B)

		return data
	}

	/// A PNG that says that it is as large as this, which is only a claim.
	static func claim(width: UInt32, height: UInt32) throws -> Data {
		var data = try photo(.png)
		let header = Data("IHDR".utf8) + [width, height].flatMap { value in (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - $0 * 8)) } } + data[24..<29]
		var checksum = ~UInt32(0)

		for byte in header {
			checksum ^= UInt32(byte)

			for _ in 0..<8 {
				checksum = checksum & 1 == 1 ? checksum >> 1 ^ 0xEDB8_8320 : checksum >> 1
			}
		}

		data.replaceSubrange(12..<33, with: header + (0..<4).map { UInt8(truncatingIfNeeded: ~checksum >> (24 - $0 * 8)) })

		return data
	}

	static func fixture(_ name: String) throws -> Data {
		let sources = try XCTUnwrap(ProcessInfo.processInfo.environment["WIRED_MAC_SOURCES"], "run this with ctest")

		return try Data(contentsOf: URL(filePath: sources).deletingLastPathComponent().appending(path: "tests/fixtures/pictures/\(name)"))
	}

	static let fixtures = ["picture.png", "picture.jpeg", "picture.gif", "picture.heic", "tiles.heic", "lossy.webp", "lossless.webp", "extended.webp"]

	/// The colours of all pixels.
	static func pixels(_ image: CGImage) throws -> Data {
		let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
			space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))

		context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))

		return Data(bytes: try XCTUnwrap(context.data), count: image.width * image.height * 4)
	}
}

/// What is checked before a picture is shown or sent, and how it is changed.
final class PictureFileTests: XCTestCase {
	private let limits = PicturePreparation(maximumBytes: 10_000_000)

	private func error(_ data: Data) -> PictureError? {
		do throws(PictureError) {
			_ = try PictureFile(data).image(maximumSide: 720)

			return nil
		} catch {
			return error
		}
	}

	// MARK: - Strangers

	func testKinds() throws {
		for name in TestPicture.fixtures {
			let file = try PictureFile(TestPicture.fixture(name))
			let image = try file.image(maximumSide: 20)

			XCTAssertEqual(file.kind.rawValue, name.split(separator: ".").last.map(String.init), name)
			XCTAssertLessThanOrEqual(max(image.width, image.height), 20, name)
		}

		for data in [Data(), Data([0x89]), Data("<svg xmlns='http://www.w3.org/2000/svg'><image href='http://127.0.0.1/'/></svg>".utf8), Data("%PDF-1.7".utf8), Data("GIF89a".utf8),
			Data("RIFF    WEBP".utf8), Data([0xFF, 0xD8, 0xFF]), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), try TestPicture.photo(.tiff),
			try TestPicture.photo(.bmp)] {
			XCTAssertEqual(error(data), .unreadable)
		}

		// The first bytes of one format before another one.
		XCTAssertEqual(error(Data([0xFF, 0xD8, 0xFF]) + (try TestPicture.photo(.tiff))), .unreadable)
	}

	/// The header decides before anything is decoded.
	func testClaims() throws {
		for (width, height) in [(16_385, 1), (1, 16_385), (16_384, 16_384), (100_000, 100_000), (0x7FFF_FFFF, 0x7FFF_FFFF)] as [(UInt32, UInt32)] {
			let data = try TestPicture.claim(width: width, height: height)

			XCTAssertTrue([.tooManyPixels, .unreadable].contains(error(data)), "\(width) × \(height)")
		}

		// One that is allowed, but has only the lines of a small one, must not take long.
		let start = ContinuousClock.now

		_ = error(try TestPicture.claim(width: 10_000, height: 10_000))
		XCTAssertLessThan(ContinuousClock.now - start, .seconds(10))
				XCTAssertEqual(error(Data(count: PictureFile.maximumBytes + 1)), .tooLarge(PictureFile.maximumBytes))
	}

	/// Files that end too early or have wrong bytes are refused or shown in part, but nothing worse happens.
	func testDamagedFiles() async throws {
		var state: UInt64 = 7

		func random(_ limit: Int) -> Int {
			state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407

			return Int(state >> 33) % limit
		}

		func use(_ data: Data) async {
			_ = PictureFile.checked(data).flatMap { PictureDetails.removed(from: $0) }

			guard let file = PictureFile.checked(data), (try? file.image(maximumSide: 64)) != nil else { return }

			let frames = PictureFrames(file, maximumSide: 64)

			for index in 0..<min(file.frameCount, 5) {
				_ = await frames.frame(index)
			}
		}

		for name in TestPicture.fixtures {
			let data = try TestPicture.fixture(name)

			for _ in 0..<15 {
				await use(data.prefix(random(data.count)))
			}

			for _ in 0..<60 {
				var damaged = data

				for _ in 0...random(6) {
					// Most of what can go wrong is at the beginning.
					damaged[random(random(2) == 0 ? min(data.count, 200) : data.count)] = UInt8(random(256))
				}

				await use(damaged)
			}
		}
	}

	func testAnimation() async throws {
		let file = try PictureFile(TestPicture.animation(delays: [10, 0, 1, 200]))
		let frames = PictureFrames(file, maximumSide: 30)
		var durations: [Duration] = []

		XCTAssertEqual(file.frameCount, 4)

		for index in 0..<4 {
			let content = await frames.frame(index)
			let frame = try XCTUnwrap(content)

			XCTAssertEqual([frame.image.width, frame.image.height], [30, 20])
			durations.append(frame.duration)
		}

		// What is too fast to be meant gets the usual time.
		XCTAssertEqual(durations, [.seconds(0.1), .seconds(0.1), .seconds(0.1), .seconds(2)])

		let missing = await frames.frame(4)

		XCTAssertNil(missing)
		XCTAssertEqual(try PictureFile(TestPicture.animation(width: 1, height: 1, delays: Array(repeating: 5, count: 2_500))).frameCount, 2_000)
		XCTAssertEqual(try PictureFile(TestPicture.fixture("picture.png")).frameCount, 1)
	}

	/// What can't be decoded in time doesn't move, but a whole screen does.
	func testLargeAnimation() throws {
		for (width, height, count) in [(1920, 1080, 3), (1920, 1200, 3), (1600, 1600, 1), (3000, 3000, 1)] {
			let data = NSMutableData(), image = try TestPicture.image(width: width, height: height)
			let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 3, nil))

			for _ in 0..<3 {
				CGImageDestinationAddImage(destination, image, nil)
			}

			XCTAssertTrue(CGImageDestinationFinalize(destination))

			let file = try PictureFile(data as Data)

			XCTAssertEqual(file.dimensions, PictureDimensions(width: width, height: height))
			XCTAssertEqual(file.frameCount, count, "\(width) × \(height)")
		}
	}

	/// A picture that asks to be turned.
	func testOrientation() throws {
		let file = try PictureFile(TestPicture.photo(orientation: 6)), image = try file.image(maximumSide: 720)

		XCTAssertEqual(file.dimensions, PictureDimensions(width: 80, height: 60))
		XCTAssertEqual(file.shownDimensions, PictureDimensions(width: 60, height: 80))
		XCTAssertEqual([image.width, image.height], [60, 80])
	}

	// MARK: - Details

	/// What can be found in a file, by the system or in its bytes.
	private func details(_ data: Data) throws -> [String] {
		let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
		let properties = source.properties
		let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
		let isPlaceKnown = properties[kCGImagePropertyGPSDictionary] != nil
		let names = [exif[kCGImagePropertyExifDateTimeOriginal], exif[kCGImagePropertyExifUserComment], tiff[kCGImagePropertyTIFFModel], tiff[kCGImagePropertyTIFFArtist]]
			.compactMap { $0 as? String }

		return (isPlaceKnown ? ["GPS"] : []) + names + (data.range(of: Data("Secret".utf8)) == nil ? [] : ["bytes"])
	}

	func testDetailsAreRemoved() throws {
		let secret = Data("Secret".utf8)

		for type in [UTType.jpeg, .png, .heic] {
			for orientation in [1, 6] {
				let data = try TestPicture.photo(type, orientation: orientation) + secret
				let original = try PictureFile(data)
				let result = try PicturePreparation(keepsOriginal: true, maximumBytes: 1_000_000).file(from: original)
				let name = "\(type), \(orientation)"

				XCTAssertTrue(try details(data).count > 3, name)
				XCTAssertEqual(try details(result.data), [], name)
				XCTAssertEqual(result.kind, original.kind, name)

				// It looks as before, which HEIC only does nearly.
				let (before, after) = try (original.image(maximumSide: 720), result.image(maximumSide: 720))

				XCTAssertEqual([before.width, before.height], [after.width, after.height], name)

				if type != .heic {
					XCTAssertEqual(try TestPicture.pixels(before), try TestPicture.pixels(after), name)
				}
			}
		}

		// The small picture in the first segment can show more than the large one.
		let small = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 22]) + Data("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 2, 1] + Data("Secret".utf8)
		let jpeg = try TestPicture.photo()
		let result = try PicturePreparation(keepsOriginal: true, maximumBytes: 1_000_000).file(from: PictureFile(small + jpeg.dropFirst(2)))

		XCTAssertNil(result.data.range(of: secret))
		XCTAssertEqual(Array(result.data.prefix(2)), [0xFF, 0xD8])
		XCTAssertNotNil(result.data.range(of: Data("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0]))
		XCTAssertEqual(try TestPicture.pixels(result.image(maximumSide: 720)), try TestPicture.pixels(PictureFile(jpeg).image(maximumSide: 720)))

		// A segment that no picture needs, and more than is needed in another one.
		let unknown = Data([0xFF, 0xD8, 0xFF, 0xF3, 0, 8]) + secret + Data([0xFF, 0xEE, 0, 20]) + Data("Adobe".utf8) + [0, 100, 0, 0, 0, 0, 1] + secret
		let known = try PicturePreparation(keepsOriginal: true, maximumBytes: 1_000_000).file(from: PictureFile(unknown + jpeg.dropFirst(2)))

		XCTAssertNil(known.data.range(of: secret))
		XCTAssertNotNil(known.data.range(of: Data([0xFF, 0xEE, 0, 14]) + Data("Adobe".utf8)))
		XCTAssertEqual(try TestPicture.pixels(known.image(maximumSide: 720)), try TestPicture.pixels(PictureFile(jpeg).image(maximumSide: 720)))

		// Fill bytes are allowed before any marker.
		let scan = try XCTUnwrap(jpeg.range(of: Data([0xFF, 0xDA])))
		let filled = jpeg[..<scan.lowerBound] + [0xFF, 0xFF] + jpeg[scan.lowerBound...].dropLast(2) + [0xFF, 0xFF, 0xFF, 0xD9]
		let clean = try PicturePreparation(keepsOriginal: true, maximumBytes: 1_000_000).file(from: PictureFile(filled + secret))

		XCTAssertNil(clean.data.range(of: secret))
		XCTAssertEqual(clean.data.suffix(4), Data([0xFF, 0xFF, 0xFF, 0xD9]))

		// Whoever wants that sends the file as it is.
		let photo = try PictureFile(TestPicture.photo())

		XCTAssertEqual(try PicturePreparation(removesDetails: false, maximumBytes: 1_000_000).file(from: photo).data, photo.data)
	}

	/// Whoever wants to send them does so, also with pictures that become other ones.
	func testDetailsAreKept() throws {
		for (type, width) in [(UTType.heic, 80), (.jpeg, 3000), (.png, 3000), (.tiff, 80)] {
			for orientation in [1, 6] {
				let name = "\(type), \(orientation)"
				let original = try PictureFile(converting: TestPicture.photo(type, width: width, height: 60, orientation: orientation))
				let result = try PicturePreparation(removesDetails: false, maximumBytes: 10_000_000).file(from: original)
				let (before, after) = try (original.image(maximumSide: 720), result.image(maximumSide: 720))

				XCTAssertEqual(try details(result.data).count, try details(original.data).count, name)
				XCTAssertTrue(try details(result.data).contains("GPS"), name)
				// It is not turned twice.
				XCTAssertEqual([before.width, before.height], [after.width, after.height], name)
				XCTAssertEqual(try details(PicturePreparation(maximumBytes: 10_000_000).file(from: original).data), [], name)
			}
		}
	}

	func testDetailsOfAnimations() throws {
		let animation = TestPicture.animation()
		// Behind the header and the colours.
		let start = 25
		let comment = Data([0x21, 0xFE, 6]) + Data("Secret".utf8) + [0], application = Data([0x21, 0xFF, 11]) + Data("XMP DataXMP".utf8) + [6] + Data("Secret".utf8) + [0]
		let original = try PictureFile(animation[..<start] + comment + application + animation[start...] + Data("Secret".utf8))
		let result = try limits.file(from: original)

		XCTAssertEqual(result.data, animation)
		XCTAssertEqual(result.frameCount, 3)

		// The blocks for the repetition and the first frame end here.
		for end in [43, 51] {
			let more = try limits.file(from: PictureFile(animation[..<end] + [6] + Data("Secret".utf8) + animation[end...]))

			XCTAssertEqual(more.data, animation, "\(end)")
		}
	}

	func testDetailsOfWebP() throws {
		func chunk(_ name: String, _ content: Data) -> Data {
			let count = content.count

			return Data(name.utf8) + (0..<4).map { UInt8(truncatingIfNeeded: count >> ($0 * 8)) } + content + Data(count: count % 2)
		}

		for name in ["lossy.webp", "lossless.webp", "extended.webp"] {
			let data = try TestPicture.fixture(name)
			let clean = try limits.file(from: PictureFile(data))
			let original = try PictureFile(data + chunk("XMP ", Data("Secret!".utf8)) + chunk("Any ", Data("Secret".utf8)))
			let result = try limits.file(from: original)

			XCTAssertEqual(result.kind, .webp, name)
			XCTAssertEqual(result.data, clean.data, name)
			XCTAssertNil(result.data.range(of: Data("Secret".utf8)), name)
			XCTAssertEqual(try TestPicture.pixels(result.image(maximumSide: 720)), try TestPicture.pixels(original.image(maximumSide: 720)), name)
			// The length in the file is that of the file.
			XCTAssertEqual(result.data[4..<8].reversed().reduce(0) { $0 << 8 | Int($1) }, result.data.count - 8, name)
		}

		// The frames of an animation have parts of their own.
		let still = try PictureFile(TestPicture.fixture("lossy.webp")), image = still.data[12...]
		let (width, height) = (UInt8(still.dimensions.width - 1), UInt8(still.dimensions.height - 1))
		let frame = Data([0, 0, 0, 0, 0, 0, width, 0, 0, height, 0, 0, 100, 0, 0, 0])

		func animation(_ more: Data) throws -> PictureFile {
			let content = chunk("VP8X", Data([2, 0, 0, 0, width, 0, 0, height, 0, 0])) + chunk("ANIM", Data(count: 6)) + chunk("ANMF", frame + image + more) + chunk("ANMF", frame + image)

			return try PictureFile(Data("RIFF".utf8) + (0..<4).map { UInt8(truncatingIfNeeded: (content.count + 4) >> ($0 * 8)) } + Data("WEBP".utf8) + content)
		}

		XCTAssertEqual(try limits.file(from: animation(chunk("Any ", Data("Secret".utf8)))).data, try animation(Data()).data)
	}

	// MARK: - Preparation

	func testLargePhoto() throws {
		let original = try PictureFile(TestPicture.photo(width: 4000, height: 3000, orientation: 6))
		let result = try limits.file(from: original)

		XCTAssertTrue(limits.changes(original))
		XCTAssertEqual(result.kind, .jpeg)
		XCTAssertEqual(result.dimensions, PictureDimensions(width: 1920, height: 2560))
		XCTAssertEqual(try details(result.data), [])

		let kept = try PicturePreparation(keepsOriginal: true, maximumBytes: 10_000_000).file(from: original)

		XCTAssertEqual(kept.dimensions, original.dimensions)
	}

	func testFormats() throws {
		let photo = try limits.file(from: PictureFile(TestPicture.photo(.heic))), kept = try PicturePreparation(keepsOriginal: true, maximumBytes: 1_000_000)
			.file(from: PictureFile(TestPicture.photo(.heic)))

		XCTAssertEqual([photo.kind, kept.kind], [.jpeg, .heic])

		// What can be seen through stays so.
		let glass = try limits.file(from: PictureFile(TestPicture.photo(.heic, isTransparent: true)))

		XCTAssertEqual(glass.kind, .png)
		XCTAssertEqual(glass.dimensions, PictureDimensions(width: 80, height: 60))

		// A format that no server takes becomes another one when the picture is chosen.
		let scan = try PictureFile(converting: TestPicture.photo(.tiff))

		XCTAssertEqual(scan.kind, .png)
		XCTAssertEqual(scan.dimensions, PictureDimensions(width: 80, height: 60))
		XCTAssertFalse(limits.changes(scan))
		XCTAssertThrowsError(try PictureFile(converting: Data("no picture".utf8)))

		// An animation is never changed, however large it is.
		let animation = try PictureFile(TestPicture.animation(width: 300, height: 10))

		XCTAssertFalse(PicturePreparation(maximumBytes: 10).changes(animation))
		XCTAssertThrowsError(try PicturePreparation(maximumBytes: 10).file(from: animation)) { XCTAssertEqual($0 as? PictureError, .tooLarge(10)) }
	}

	/// The server only takes a number of bytes.
	func testLimit() throws {
		let noise = try PictureFile(TestPicture.photo(.png, width: 1500, height: 1200, isNoise: true))
		let result = try PicturePreparation(maximumBytes: 1_500_000).file(from: noise)

		XCTAssertGreaterThan(noise.data.count, 1_500_000)
		XCTAssertEqual(result.kind, .jpeg)
		XCTAssertLessThanOrEqual(result.data.count, 1_500_000)

		// What is transparent stays so, and gets smaller instead.
		let glass = try PictureFile(TestPicture.photo(.png, width: 1500, height: 1200, isNoise: true, isTransparent: true))
		let small = try PicturePreparation(maximumBytes: 4_000_000).file(from: glass)

		XCTAssertEqual(small.kind, .png)
		XCTAssertLessThan(small.dimensions.width, 1500)

		XCTAssertThrowsError(try PicturePreparation(maximumBytes: 1000).file(from: noise)) { XCTAssertEqual($0 as? PictureError, .tooLarge(1000)) }
		XCTAssertThrowsError(try PicturePreparation(keepsOriginal: true, maximumBytes: 1000).file(from: noise)) {
			XCTAssertEqual($0 as? PictureError, .tooLarge(1000))
		}
	}

	func testNames() {
		XCTAssertEqual(Picture.Kind.jpeg.fileName("Harbor.HEIC"), "Harbor.jpg")
		XCTAssertEqual(Picture.Kind.png.fileName("a/b\n.png"), "a:b .png")
		XCTAssertEqual(Picture.Kind.gif.fileName("..").suffix(4), ".gif")
		XCTAssertEqual(Picture.Kind.gif.fileName(""), "Picture.gif")
		XCTAssertEqual(Picture.Kind.webp.fileName(String(repeating: "é", count: 500)).utf8.count, 200)
	}

	// MARK: - Cache

	private func makeCache(maximumSize: Int = 1000) -> (cache: PictureCache, folder: URL) {
		let folder = FileManager.default.temporaryDirectory.appending(path: "WiredPictures-\(UUID().uuidString)")

		addTeardownBlock {
			try? FileManager.default.removeItem(at: folder)
		}

		return (PictureCache(folder: folder, maximumSize: maximumSize), folder)
	}

	private func section(_ login: String = "alex", store: String = "one") -> PictureCache.Section {
		PictureCache.Section(server: ServerAddress(host: "harbor.example.com"), login: login, store: store)
	}

	private func files(_ folder: URL) -> [URL] {
		(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { !$0.hasDirectoryPath }
	}

	func testCache() async throws {
		let (cache, folder) = makeCache()
		let harbor = Data("harbor".utf8), lighthouse = Data("lighthouse".utf8)

		await cache.save(harbor, of: 31, in: 7, of: section())
		await cache.save(lighthouse, of: 32, in: 7, of: section())
		await cache.save(lighthouse, of: 33, in: 8, of: section())

		var data = await cache.data(of: 31, in: 7, of: section())
		XCTAssertEqual(data, harbor)

		// Neither another entry, another account nor another store has it.
		for (entry, section) in [(8, section()), (7, section("mira")), (7, section(store: "two"))] as [(EntryID, PictureCache.Section)] {
			data = await cache.data(of: 31, in: entry, of: section)
			XCTAssertNil(data)
		}

		// The entry has lost one, and then it is deleted.
		await cache.remove(7, of: section(), keeping: [32])
		data = await cache.data(of: 31, in: 7, of: section())
		XCTAssertNil(data)
		data = await cache.data(of: 32, in: 7, of: section())
		XCTAssertEqual(data, lighthouse)
		await cache.remove(7, of: section())
		XCTAssertEqual(files(folder).count, 1)

		// The server has a new store, which says nothing about the pictures of another account.
		await cache.save(harbor, of: 31, in: 7, of: section("mira"))
		await cache.removeOthers(than: section(store: "two"))
		data = await cache.data(of: 33, in: 8, of: section())
		XCTAssertNil(data)
		data = await cache.data(of: 31, in: 7, of: section("mira"))
		XCTAssertEqual(data, harbor)
		await cache.removeAll(of: section("mira"))
		XCTAssertEqual(files(folder), [])
	}

	func testCacheIsLimited() async throws {
		let (cache, folder) = makeCache()

		for number in 1...20 as ClosedRange<EntryID> {
			await cache.save(Data(count: 100), of: number, in: number, of: section())
			try await Task.sleep(for: .milliseconds(5))
			// This one is seen again and again.
			_ = await cache.data(of: 1, in: 1, of: section())
			XCTAssertLessThanOrEqual(files(folder).count, 11)
		}

		let first = await cache.data(of: 1, in: 1, of: section()), second = await cache.data(of: 2, in: 2, of: section()), last = await cache.data(of: 20, in: 20, of: section())

		XCTAssertEqual([first?.count, second?.count, last?.count], [100, nil, 100])

		// One that needs much of the space, and all others after some weeks.
		await cache.save(Data(count: 300), of: 50, in: 50, of: section())
		XCTAssertFalse(files(folder).contains { $0.lastPathComponent == "50" })

		for url in files(folder) {
			try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-31 * 86_400)], ofItemAtPath: url.path)
		}

		// The first one that is saved after the start of the application looks at all.
		await PictureCache(folder: folder, maximumSize: 1000).save(Data(count: 1), of: 60, in: 60, of: section())
		XCTAssertEqual(files(folder).count, 1)

		for url in files(folder) {
			try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-31 * 86_400)], ofItemAtPath: url.path)
		}

		await PictureCache(folder: folder, maximumSize: 1000).removeOthers(than: section())
		XCTAssertEqual(files(folder), [])
	}
}

private extension PictureFile {
	static func checked(_ data: Data) -> PictureFile? {
		try? PictureFile(data)
	}
}
