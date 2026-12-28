import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Why a picture can't be sent or shown.
enum PictureError: Error, Equatable {
	/// It is damaged, or none of the pictures that this client reads.
	case unreadable
	/// The server says that it is of a kind that this client doesn't know.
	case unknownKind
	/// With the most bytes that are possible.
	case tooLarge(Int)
	/// It has too many pixels to be decoded.
	case tooManyPixels
	/// It was deleted, has expired, or belongs to a message that the user can't read.
	case gone
	case notAllowed
	/// The server takes no more at the moment.
	case busy
	/// The server has not told in time whether it has the picture.
	case noAnswer
	/// The connection has ended, or another error has come.
	case failed(String)
}

extension PictureError: LocalizedError {
	var errorDescription: String? {
		switch self {
		case .unreadable: String(localized: "The picture is damaged, or not a picture.")
		case .unknownKind: String(localized: "This kind of picture can't be shown.")
		case .tooLarge(let limit): String(localized: "The picture is too large. At most \(limit.formatted(.byteCount(style: .file))) are possible.")
		case .tooManyPixels: String(localized: "The picture has too many pixels.")
		case .gone: String(localized: "The picture was deleted or has expired.")
		case .notAllowed: String(localized: "The server does not allow this picture.")
		case .busy: String(localized: "The server takes no more pictures at the moment. Please try again later.")
		case .noAnswer: String(localized: "The server did not confirm the picture.")
		case .failed(let reason): reason
		}
	}

	/// Whether it can be different the next time.
	var isTemporary: Bool {
		switch self {
		case .busy, .noAnswer, .failed: true
		case .unreadable, .unknownKind, .tooLarge, .tooManyPixels, .gone, .notAllowed: false
		}
	}
}

extension Picture.Kind {
	/// The format by the first bytes of a file, whatever its name is. The decoders of the system for other formats never get to see it.
	init?(content: Data) {
		let bytes = [UInt8](content.prefix(12))

		if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
			self = .png
		} else if bytes.starts(with: [0xFF, 0xD8, 0xFF]) {
			self = .jpeg
		} else if bytes.starts(with: "GIF87a".utf8) || bytes.starts(with: "GIF89a".utf8) {
			self = .gif
		} else if bytes.starts(with: "RIFF".utf8), bytes.dropFirst(8).elementsEqual("WEBP".utf8) {
			self = .webp
		} else if bytes.dropFirst(4).starts(with: "ftyp".utf8),
			["heic", "heix", "heim", "heis", "mif1"].contains(where: { bytes.dropFirst(8).elementsEqual($0.utf8) }) {
			self = .heic
		} else {
			return nil
		}
	}

	var type: UTType {
		switch self {
		case .png: .png
		case .jpeg: .jpeg
		case .gif: .gif
		case .heic: .heic
		case .webp: .webP
		}
	}

	var fileExtension: String {
		switch self {
		case .jpeg: "jpg"
		case .png, .gif, .heic, .webp: rawValue
		}
	}

	/// For pictures whose own names could tell something, such as a place or a time. It is not translated, because that would tell the
	/// language of the user.
	static let neutralName = "Picture"

	/// A name that a server accepts, with the extension of what the file is or has become.
	func fileName(_ name: String) -> String {
		let maximumLength = 200
		let base = URL(filePath: "/" + name.plainLine.replacing("/", with: ":")).deletingPathExtension().lastPathComponent
			.prefix(bytes: maximumLength - fileExtension.utf8.count - 1)

		return "\(["", "/"].contains(base) ? String(localized: "Picture") : base).\(fileExtension)"
	}
}

/// The content of a picture. It can come from strangers, so nothing is decoded before its kind and its dimensions are known.
struct PictureFile: Sendable {
	static let maximumBytes = 100_000_000
	/// The rest of a longer animation is not shown.
	private static let maximumFrames = 2_000
	/// A larger animation stays still, since each frame has to be decoded in time. A whole screen with 1920 × 1200 is possible.
	private static let maximumAnimatedPixels = 2_500_000

	let data: Data
	let kind: Picture.Kind
	/// Before any rotation that the file asks for.
	let dimensions: PictureDimensions
	/// As it is seen, after that rotation.
	let shownDimensions: PictureDimensions
	/// More than one if it is animated.
	let frameCount: Int

	init(_ data: Data) throws(PictureError) {
		guard data.count <= Self.maximumBytes else { throw .tooLarge(Self.maximumBytes) }

		guard let kind = Picture.Kind(content: data), let source = CGImageSourceCreateWithData(data as CFData, nil),
			let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), type == kind.type || kind == .heic && type == .heif,
			let dimensions = source.dimensions else { throw .unreadable }

		guard dimensions.isAllowed else { throw .tooManyPixels }

		self.data = data
		self.kind = kind
		self.dimensions = dimensions
		// From 5 on, the sides are exchanged.
		shownDimensions = (source.properties[kCGImagePropertyOrientation] as? Int ?? 1) < 5 ? dimensions
			: PictureDimensions(width: dimensions.height, height: dimensions.width)
		frameCount = kind == .gif && dimensions.pixelCount <= Self.maximumAnimatedPixels
			? min(max(CGImageSourceGetCount(source), 1), Self.maximumFrames) : 1
	}

	/// What it says about the place, the time and the camera.
	var details: [CFString: Any] {
		CGImageSourceCreateWithData(data as CFData, nil)?.details ?? [:]
	}

	/// Decodes the picture, or its first frame, turned as it has to be seen.
	func image(maximumSide: Int) throws(PictureError) -> CGImage {
		guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = source.image(maximumSide: maximumSide) else { throw .unreadable }

		return image
	}
}

/// All animations share the time of one processor. If there are too many, they are slower.
@globalActor
actor FrameDecoder {
	static let shared = FrameDecoder()
}

/// Decodes the frames of an animation one after the other, so that never more than one of them is in the memory.
@FrameDecoder
class PictureFrames {
	struct Frame {
		let image: CGImage
		/// How long it is shown.
		let duration: Duration
		var decodingTime = Duration.zero
	}

	/// Nobody means what is faster. Other programs show such frames for this time as well.
	private static let shortestDelay = 0.02
	private static let usualDelay = 0.1

	private let data: Data
	private let maximumSide: Int
	private lazy var source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)

	nonisolated init(_ file: PictureFile, maximumSide: Int) {
		data = file.data
		self.maximumSide = maximumSide
	}

	/// Returns `nil` if the frame is damaged.
	func frame(_ index: Int) -> Frame? {
		let start = ContinuousClock.now

		guard let source, let image = source.image(index, maximumSide: maximumSide) else { return nil }

		let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
		let values = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
		let delay = (values?[kCGImagePropertyGIFUnclampedDelayTime] ?? values?[kCGImagePropertyGIFDelayTime]) as? Double ?? 0

		return Frame(image: image, duration: .seconds(delay < Self.shortestDelay ? Self.usualDelay : min(delay, 60)), decodingTime: ContinuousClock.now - start)
	}
}
