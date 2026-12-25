import Foundation

/// One of the files of a transfer.
struct TransferItem: Equatable, Sendable {
	var remotePath: String
	/// The final place of a download, or the file to send.
	var url: URL
	var size: UInt64
}

extension [TransferItem] {
	/// The files on this computer with a resource fork, which Wired can't send.
	var withResourceFork: [TransferItem] {
		filter { getxattr($0.url.path, XATTR_RESOURCEFORK_NAME, nil, 0, 0, 0) > 0 }
	}
}

/// The files of a transfer that are left to do, and those that are not.
struct TransferListing: Sendable {
	var items: [TransferItem]
	var finishedCount = 0
	var finishedSize: UInt64 = 0
	var skippedCount = 0
}

/// What is left to do for a folder from a server.
struct DownloadPlan: Sendable {
	private(set) var items: [TransferItem] = []
	/// The files that are already there.
	private(set) var finishedCount = 0
	private(set) var finishedSize: UInt64 = 0
	/// The files whose names or places are not safe.
	private(set) var skippedCount = 0

	private var knownFolders: Set<String> = []

	/// Creates the folders. The destination must exist and have no links in its path.
	init(_ files: [RemoteFile], of folder: String, into destination: URL, cancellation: Cancellation = Cancellation()) throws {
		for file in files {
			try cancellation.check()

			guard let names = RemotePath.names(of: file.path, below: folder), !names.isEmpty else {
				skippedCount += 1

				continue
			}

			do {
				try add(file, names: names, to: destination)
			} catch TransferError.unusableName {
				skippedCount += 1
			}
		}
	}

	private mutating func add(_ file: RemoteFile, names: [String], to destination: URL) throws {
		var folder = destination

		for name in file.kind == .file ? names.dropLast() : names[...] {
			folder = folder.appending(path: try DownloadLocation.folderName(for: name), directoryHint: .isDirectory)

			if !knownFolders.contains(folder.path) {
				try create(folder)
				knownFolders.insert(folder.path)
			}
		}

		guard file.kind == .file, let name = names.last else { return }

		let location = try DownloadLocation(name, in: folder)

		if !location.hasUsableName || location.partialURL.kind == .link || location.url.kind == .link {
			skippedCount += 1
		} else if location.exists {
			finishedCount += 1
			finishedSize &+= file.size
		} else {
			items.append(TransferItem(remotePath: file.path, url: location.url, size: file.size))
		}
	}

	/// The parent is known to be no link. A link in the way would lead somewhere else.
	private func create(_ folder: URL) throws {
		switch folder.kind {
		case .folder: break
		case .link, .other: throw TransferError.unusableName(folder.lastPathComponent)
		case nil:
			guard mkdir(folder.path, 0o777) == 0 else {
				throw TransferError.isAboutName(errno) ? .unusableName(folder.lastPathComponent) : TransferError.system(folder)
			}
		}
	}
}

/// The files and folders to send for a folder of this computer. Hidden ones stay here, also the icons of folders.
struct UploadPlan: Sendable {
	/// In the order in which they have to be created.
	private(set) var folders: [String] = []
	private(set) var items: [TransferItem] = []
	/// The files and folders whose names a server would not take.
	private(set) var skippedCount = 0

	init(_ url: URL, to remotePath: String, cancellation: Cancellation = Cancellation()) throws {
		try add(url, as: remotePath, cancellation: cancellation)
	}

	private mutating func add(_ folder: URL, as remotePath: String, cancellation: Cancellation) throws {
		folders.append(remotePath)

		let names: [String]

		do {
			names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
		} catch {
			throw TransferError.notAccessible(folder.path, reason: error.localizedDescription)
		}

		for name in names.sorted(using: .localizedStandard) where !name.hasPrefix(".") && name != "Icon\r" {
			try cancellation.check()

			let url = folder.appending(path: name, directoryHint: .notDirectory)
			let path = RemotePath.child(name, of: remotePath)
			var status = stat()

			if !Self.isUsableName(name) {
				skippedCount += 1
			} else if url.kind == .folder {
				try add(url, as: path, cancellation: cancellation)
			} else if stat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG {
				items.append(TransferItem(remotePath: path, url: url, size: UInt64(status.st_size)))
			}
		}
	}

	/// A server would take a part of a download for a part of an upload, and refuses invisible characters.
	static func isUsableName(_ name: String) -> Bool {
		!DownloadLocation.isPartialName(name) && name == name.printableLine
	}

	/// Leaves out what the server already has.
	mutating func remove(_ paths: Set<String>) -> [TransferItem] {
		let existing = items.filter { paths.contains($0.remotePath) }

		items.removeAll { paths.contains($0.remotePath) }

		return existing
	}
}
