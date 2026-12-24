import Foundation

/// How a file can be shown without another program.
enum PreviewKind: Sendable {
	case text, dosText, richText, document, image

	private static let textExtensions: Set = [
		"", "1", "2", "3", "4", "5", "6", "7", "8", "9", "c", "cc", "cgi", "conf", "css", "csv", "diff", "h", "htm", "html", "in", "java", "json",
		"log", "m", "md", "patch", "pem", "php", "pl", "plist", "pod", "rb", "s", "sh", "shtm", "shtml", "status", "strings", "swift", "tcl", "text",
		"txt", "xml",
	]
	private static let imageExtensions: Set = ["bmp", "gif", "heic", "jpeg", "jpg", "png", "tif", "tiff", "webp"]
	private static let maximumTextSize = 4 * 1024 * 1024
	private static let maximumSize = 100 * 1024 * 1024

	/// `nil` if there is no way, or if the file is too large.
	init?(_ file: RemoteFile) {
		guard !file.isFolder else { return nil }

		switch file.fileExtension {
		case let name where Self.textExtensions.contains(name): self = .text
		case "nfo": self = .dosText
		case "rtf": self = .richText
		case "pdf": self = .document
		case let name where Self.imageExtensions.contains(name): self = .image
		default: return nil
		}

		let maximumSize = switch self {
		case .text, .dosText, .richText: Self.maximumTextSize
		case .document, .image: Self.maximumSize
		}

		if file.size > maximumSize {
			return nil
		}
	}
}
