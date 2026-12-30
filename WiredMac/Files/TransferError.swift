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
	/// The file became shorter while it was sent, or longer again and again while it was loaded.
	case fileChanged(String)
	/// The file is another one than when its upload began, so the part on the server does not belong to it any more.
	case uploadOutdated(String)
	/// The upload is complete, but the server has something else with its name.
	case nameTaken(String)
	/// A part of a download, which a server would take for a part of an upload.
	case partialFile(String)
	/// The file is larger than the list said, too large for a preview.
	case tooLarge(String)
	/// The server could not begin with one of several uploads in its queue.
	case unknownUpload
	/// A file on this computer, with the reason of the system.
	case notAccessible(String, reason: String)

	/// Whether an error of the system means that only this name can't be used.
	static func isAboutName(_ code: Int32) -> Bool {
		[ENAMETOOLONG, EILSEQ, EINVAL].contains(code)
	}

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
		case .invalidOffset, .unusableName, .tooManyFiles, .fileChanged, .uploadOutdated, .nameTaken, .partialFile, .tooLarge, .unknownUpload: String(localized: "Transfer Failed")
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
			String(localized: "“\(name)” was changed during the transfer.")
		case .uploadOutdated(let name):
			String(localized: "“\(name)” can't be continued, because the file was changed after its upload had begun. To send it from the beginning, delete “\(name + DownloadLocation.partialExtension)” on the server and continue the upload, or upload the file with another name.")
		case .nameTaken(let name):
			String(localized: "“\(name)” was sent, but the server has another file with this name.")
		case .partialFile(let name):
			String(localized: "“\(name)” is a download that is not complete, and can't be sent.")
		case .tooLarge(let name):
			String(localized: "“\(name)” is too large for a preview.")
		case .unknownUpload:
			String(localized: "The server could not start one of the uploads in its queue, but does not say which one.")
		case .notAccessible(let path, let reason):
			String(localized: "“\(path)” could not be read or written: \(reason)")
		}
	}
}
