import Foundation

enum TransferError: Error, Equatable {
	case otherCertificate
	/// The server wants to continue where the file does not end.
	case invalidOffset
	/// Something with the same path is already being transferred.
	case alreadyTransferring(String)
	/// The file that has already been loaded in part is another one than that on the server.
	case checksumMismatch(String)
	case unusableName(String)
	case tooManyFiles
	/// The file became shorter while it was sent.
	case fileChanged(String)
	/// A file on this computer, with the reason of the system.
	case notAccessible(String, reason: String)

	/// The last error of the system.
	static func system(_ url: URL) -> TransferError {
		.notAccessible(url.path, reason: String(cString: strerror(errno)))
	}
}

extension TransferError: LocalizedError {
	var errorDescription: String? {
		switch self {
		case .otherCertificate: String(localized: "Certificate Changed")
		case .alreadyTransferring: String(localized: "Transfer Exists")
		case .checksumMismatch: String(localized: "Checksum Mismatch")
		case .notAccessible: String(localized: "File Not Accessible")
		case .invalidOffset, .unusableName, .tooManyFiles, .fileChanged: String(localized: "Transfer Failed")
		}
	}

	var failureReason: String? {
		switch self {
		case .otherCertificate:
			String(localized: "The transfer was stopped, because the server used another certificate for it than for the login.")
		case .invalidOffset:
			String(localized: "The server wants to continue at a place that this file does not have.")
		case .alreadyTransferring(let name):
			String(localized: "“\(name)” is already being transferred.")
		case .checksumMismatch(let name):
			String(localized: "“\(name)” could not be continued, because the file on the server is another one now.")
		case .unusableName(let name):
			String(localized: "“\(name)” can't be used as the name of a file.")
		case .tooManyFiles:
			String(localized: "The folder has too many files.")
		case .fileChanged(let name):
			String(localized: "“\(name)” was changed while it was sent.")
		case .notAccessible(let path, let reason):
			String(localized: "“\(path)” could not be read or written: \(reason)")
		}
	}
}
