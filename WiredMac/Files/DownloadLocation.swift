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
		url = folder.appending(path: try Self.finalName(for: name), directoryHint: .notDirectory)
	}

	private init(url: URL) {
		self.url = url
	}

	/// The name of a complete file, without invisible characters. It never looks like that of a partial file, which
	/// could be the one of another download.
	static func finalName(for name: String) throws -> String {
		var finalName = name[...]

		while let range = partialExtension(of: finalName) {
			finalName = finalName[..<range.lowerBound]
		}

		guard RemotePath.isValidName(String(finalName)) else { throw TransferError.unusableName(name.printableLine) }

		return String(finalName).printableLine
	}

	/// The name of a folder, which must not take the place of a partial file.
	static func folderName(for name: String) throws -> String {
		guard RemotePath.isValidName(name), !isPartialName(name) else { throw TransferError.unusableName(name.printableLine) }

		return name.printableLine
	}

	static func isPartialName(_ name: String) -> Bool {
		partialExtension(of: name[...]) != nil
	}

	/// Most volumes don't distinguish upper and lower case.
	private static func partialExtension(of name: Substring) -> Range<String.Index>? {
		name.range(of: partialExtension, options: [.caseInsensitive, .anchored, .backwards])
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
			if errno == ENOTSUP, try reserveAndRename(to: target) {
				return target
			}

			guard errno == EEXIST || target.kind != nil else { throw TransferError.system(target) }
		}

		preconditionFailure("There is always another number")
	}

	/// Creates an empty file, which fails if there is something with this name, and replaces only that. Returns `false`
	/// if the name is taken.
	func reserveAndRename(to target: URL) throws -> Bool {
		let descriptor = Darwin.open(target.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o666)

		guard descriptor >= 0 else {
			guard errno == EEXIST else { throw TransferError.system(target) }

			return false
		}

		close(descriptor)

		guard rename(partialURL.path, target.path) == 0 else {
			let error = TransferError.system(target)

			unlink(target.path)

			throw error
		}

		return true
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
