import Foundation

/// Keeps the pictures of stored entries on the disk, so that they are not loaded again. Each entry has a folder of its own.
///
/// The pictures of private messages never get here, because the server deletes them soon.
actor PictureCache {
	/// Servers usually delete the chat after this time, without a message about each line.
	private static let maximumAge: TimeInterval = 7 * 24 * 60 * 60

	private let folder: URL
	private let maximumSize: Int
	/// The bytes of all pictures, after they were counted once.
	private var size: Int?

	init(folder: URL, maximumSize: Int = 200_000_000) {
		self.folder = folder
		self.maximumSize = maximumSize
	}

	static var usualFolder: URL {
		.applicationCaches.appending(path: "Pictures", directoryHint: .isDirectory)
	}

	func data(of picture: EntryID, in entry: EntryID, of section: CacheSection) -> Data? {
		let url = url(of: entry, in: section).appending(path: "\(picture)", directoryHint: .notDirectory)

		guard let data = try? Data(contentsOf: url) else { return nil }

		CachedFile.touch(url)

		return data
	}

	/// Without space for it, the picture is loaded again the next time.
	func save(_ data: Data, of picture: EntryID, in entry: EntryID, of section: CacheSection) {
		let folder = url(of: entry, in: section)

		guard data.count <= maximumSize / 4, (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
			(try? data.write(to: folder.appending(path: "\(picture)", directoryHint: .notDirectory), options: .atomic)) != nil else { return }

		size = size.map { $0 + data.count }

		if size.map({ $0 > maximumSize }) ?? true {
			trim()
		}
	}

	/// Removes the pictures of an entry except for those that it still has.
	func remove(_ entry: EntryID, of section: CacheSection, keeping pictures: [EntryID] = []) {
		let folder = url(of: entry, in: section), names = pictures.map(String.init)

		for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !names.contains(name) {
			try? FileManager.default.removeItem(at: folder.appending(path: name))
		}

		// This fails as long as there is something in it.
		rmdir(folder.path)
	}

	func removeAll(of section: CacheSection) {
		try? FileManager.default.removeItem(at: section.folder(in: folder))
		size = nil
	}

	/// Removes what the server had stored before, whose numbers now belong to something else. The first time, this also
	/// looks for what is too old.
	func removeOthers(than section: CacheSection) {
		if section.removeOthers(in: folder) {
			size = nil
		}

		if size == nil {
			trim()
		}
	}

	/// Removes what was not seen for a long time, and then the oldest ones until there is some space again.
	private func trim() {
		let items = CachedFile.all(in: folder)
		let total = items.reduce(0) { $0 + $1.size }
		var rest = total

		for item in items where item.lastUse.timeIntervalSinceNow < -Self.maximumAge || total > maximumSize && rest > maximumSize * 3 / 4 {
			if (try? FileManager.default.removeItem(at: item.url)) != nil {
				rest -= item.size
				rmdir(item.url.deletingLastPathComponent().path)
			}
		}

		size = rest
	}

	private func url(of entry: EntryID, in section: CacheSection) -> URL {
		section.folder(in: folder).appending(path: "\(entry)", directoryHint: .isDirectory)
	}
}
