import Foundation

/// What went wrong with which file.
enum FileError: LocalizedError {
	case unreadable(String, Int32)
	case unwritable(String, Int32)

	var errorDescription: String? {
		switch self {
		case .unreadable(let path, _): String(localized: "Could not read “\(path)”")
		case .unwritable(let path, _): String(localized: "Could not create “\(path)”")
		}
	}

	var recoverySuggestion: String? {
		switch self {
		case .unreadable(_, let code), .unwritable(_, let code): String(cString: strerror(code))
		}
	}
}
