import Foundation

/// The place of a downloaded file.
///
/// Until the file is complete it has another name. The previous client uses the same one, so that either can continue
/// what the other has begun.
struct DownloadLocation: Hashable, Sendable {
	static let partialExtension = ".WiredTransfer"

	let url: URL

	/// The name comes from the server, and must not lead out of the folder. The folder itself must not be a link.
	init(_ name: String, in folder: URL) throws {
		let name = String(name.hasSuffix(Self.partialExtension) ? name.dropLast(Self.partialExtension.count) : name[...])

		url = folder.appending(path: try Self.localName(for: name), directoryHint: .notDirectory)
	}

	private init(url: URL) {
		self.url = url
	}

	/// Replaces invisible characters in a name of the server.
	static func localName(for name: String) throws -> String {
		guard RemotePath.isValidName(name) else { throw TransferError.unusableName(name.printableLine) }

		return name.printableLine
	}

	var partialURL: URL {
		URL(filePath: url.path + Self.partialExtension, directoryHint: .notDirectory)
	}

	/// Whether there is something with the final name, which may be a link that leads nowhere.
	var exists: Bool {
		url.kind != nil
	}

	/// Whether the volume can have a file with this name, which is longer while it is loaded.
	var hasUsableName: Bool {
		var status = stat()

		return lstat(partialURL.path, &status) == 0 || !TransferError.isAboutName(errno)
	}

	/// This name, or "name 2", "name 3" and so on.
	func alternative(_ number: Int) -> DownloadLocation {
		guard number > 1 else { return self }

		let name = url.deletingPathExtension().lastPathComponent
		let numberedName = url.pathExtension.isEmpty ? "\(name) \(number)" : "\(name) \(number).\(url.pathExtension)"

		return DownloadLocation(url: url.deletingLastPathComponent().appending(path: numberedName, directoryHint: .notDirectory))
	}

	/// Where a download can continue, or `nil` if the partial file is another one than that on the server. A short file
	/// can't be compared, so it starts again.
	func offset(size remoteSize: UInt64, checksum: String) throws -> UInt64? {
		guard partialURL.kind != nil else { return 0 }

		let file = try LocalFile(reading: partialURL)
		let size = try file.size

		guard size >= LocalFile.checksumLength else { return 0 }

		return try size <= remoteSize && file.checksum() == checksum ? size : nil
	}

	func open(at offset: UInt64) throws -> LocalFile {
		try LocalFile(writing: partialURL, from: offset)
	}

	/// Gives the complete file its name, or the next one that is free. Nothing is replaced.
	func complete() throws -> URL {
		partialURL.quarantine()

		for number in 1... {
			let target = alternative(number).url

			if renamex_np(partialURL.path, target.path, UInt32(RENAME_EXCL)) == 0 {
				return target
			}

			// Some volumes of other systems can't do this in one step.
			if errno == ENOTSUP, target.kind == nil, rename(partialURL.path, target.path) == 0 {
				return target
			}

			guard errno == EEXIST || target.kind != nil else { throw TransferError.system(target) }
		}

		preconditionFailure("There is always another number")
	}
}

extension URL {
	enum Kind {
		case folder, link, other
	}

	/// What is at this path, without following a link.
	var kind: Kind? {
		var status = stat()

		guard lstat(path, &status) == 0 else { return nil }

		return switch status.st_mode & S_IFMT {
		case S_IFDIR: .folder
		case S_IFLNK: .link
		default: .other
		}
	}

	/// The path without links, so that the same folder never has two names.
	func resolvingLinks() throws -> URL {
		guard let path = realpath(path, nil) else { throw TransferError.system(self) }

		defer { free(path) }

		return URL(filePath: String(cString: path), directoryHint: .isDirectory)
	}

	/// Makes the system ask before it opens a program from a server.
	func quarantine() {
		var url = self
		var values = URLResourceValues()

		values.quarantineProperties = [
			kLSQuarantineAgentNameKey as String: ProcessInfo.processInfo.processName,
			kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
		]

		// Volumes without extended attributes can't keep this.
		try? url.setResourceValues(values)
	}
}
