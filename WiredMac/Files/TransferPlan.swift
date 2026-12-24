import Foundation

/// One of the files of a transfer.
struct TransferItem: Equatable, Sendable {
	var remotePath: String
	/// The final place of a download, or the file to send.
	var url: URL
	var size: UInt64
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
	init(_ files: [RemoteFile], of folder: String, into destination: URL) throws {
		for file in files {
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
			folder = folder.appending(path: try DownloadLocation.localName(for: name), directoryHint: .isDirectory)

			if !knownFolders.contains(folder.path) {
				try create(folder)
				knownFolders.insert(folder.path)
			}
		}

		guard file.kind == .file, let name = names.last else { return }

		let location = try DownloadLocation(name, in: folder)

		if location.partialURL.kind == .link || location.url.kind == .link {
			skippedCount += 1
		} else if location.exists {
			finishedCount += 1
			finishedSize += file.size
		} else {
			items.append(TransferItem(remotePath: file.path, url: location.url, size: file.size))
		}
	}

	/// The parent is known to be no link. A link in the way would lead somewhere else.
	private func create(_ folder: URL) throws {
		switch folder.kind {
		case .folder: break
		case .link, .other: throw TransferError.unusableName(folder.lastPathComponent)
		case nil: guard mkdir(folder.path, 0o777) == 0 else { throw TransferError.system(folder) }
		}
	}
}

/// The files and folders to send for a folder of this computer. Hidden ones stay here.
struct UploadPlan: Sendable {
	/// In the order in which they have to be created.
	private(set) var folders: [String] = []
	private(set) var items: [TransferItem] = []

	init(_ url: URL, to remotePath: String) throws {
		try add(url, as: remotePath)
	}

	private mutating func add(_ folder: URL, as remotePath: String) throws {
		folders.append(remotePath)

		let names: [String]

		do {
			names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
		} catch {
			throw TransferError.notAccessible(folder.path, reason: error.localizedDescription)
		}

		for name in names.sorted(using: .localizedStandard) where !name.hasPrefix(".") {
			let url = folder.appending(path: name, directoryHint: .notDirectory)
			let path = RemotePath.child(name, of: remotePath)
			var status = stat()

			if url.kind == .folder {
				try add(url, as: path)
			} else if stat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG {
				items.append(TransferItem(remotePath: path, url: url, size: UInt64(status.st_size)))
			}
		}
	}

	/// Leaves out what the server already has.
	mutating func remove(_ paths: Set<String>) -> [TransferItem] {
		let existing = items.filter { paths.contains($0.remotePath) }

		items.removeAll { paths.contains($0.remotePath) }

		return existing
	}
}
