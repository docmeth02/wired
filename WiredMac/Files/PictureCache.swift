import CryptoKit
import Foundation

/// Keeps the pictures of stored entries on the disk, so that they are not loaded again. Each entry has a folder of its own.
///
/// The pictures of private messages never get here, because the server deletes them soon.
actor PictureCache {
	/// The pictures of a server as long as its numbers mean the same.
	struct Section: Hashable, Sendable {
		fileprivate let server: String
		fileprivate let store: String

		init(server: ServerAddress, login: String, store: String) {
			// Another account can see other pictures.
			self.server = Self.name("\(server.key)\n\(login)")
			self.store = Self.name(store)
		}

		private static func name(_ string: String) -> String {
			SHA256.hash(data: Data(string.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
		}
	}

	private struct Item {
		var url: URL
		var size: Int
		var lastUse: Date
	}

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

	/// The folder of this application for what can be loaded again.
	static var usualFolder: URL {
		URL.cachesDirectory.appending(path: Bundle.main.bundleIdentifier ?? "Wired Client").appending(path: "Pictures", directoryHint: .isDirectory)
	}

	func data(of picture: EntryID, in entry: EntryID, of section: Section) -> Data? {
		var url = url(of: entry, in: section).appending(path: "\(picture)", directoryHint: .notDirectory)

		guard let data = try? Data(contentsOf: url) else { return nil }

		var values = URLResourceValues()

		values.contentModificationDate = .now
		try? url.setResourceValues(values)

		return data
	}

	/// Without space for it, the picture is loaded again the next time.
	func save(_ data: Data, of picture: EntryID, in entry: EntryID, of section: Section) {
		let folder = url(of: entry, in: section)

		guard data.count <= maximumSize / 4, (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
			(try? data.write(to: folder.appending(path: "\(picture)", directoryHint: .notDirectory), options: .atomic)) != nil else { return }

		size = size.map { $0 + data.count }

		if size.map({ $0 > maximumSize }) ?? true {
			trim()
		}
	}

	/// Removes the pictures of an entry except for those that it still has.
	func remove(_ entry: EntryID, of section: Section, keeping pictures: [EntryID] = []) {
		let folder = url(of: entry, in: section), names = pictures.map(String.init)

		for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !names.contains(name) {
			try? FileManager.default.removeItem(at: folder.appending(path: name))
		}

		// This fails as long as there is something in it.
		rmdir(folder.path)
	}

	func removeAll(of section: Section) {
		try? FileManager.default.removeItem(at: folder.appending(path: section.server).appending(path: section.store))
		size = nil
	}

	/// Removes what the server had stored before, whose numbers now belong to something else. The first time, this also
	/// looks for what is too old.
	func removeOthers(than section: Section) {
		let folder = folder.appending(path: section.server)

		for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name != section.store {
			try? FileManager.default.removeItem(at: folder.appending(path: name))
			size = nil
		}

		if size == nil {
			trim()
		}
	}

	/// Removes what was not seen for a long time, and then the oldest ones until there is some space again.
	private func trim() {
		let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
		let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))?.compactMap { $0 as? URL } ?? []
		let items = files.compactMap { url in
			(try? url.resourceValues(forKeys: keys)).flatMap { values in
				values.isRegularFile == true ? Item(url: url, size: values.fileSize ?? 0, lastUse: values.contentModificationDate ?? .distantPast) : nil
			}
		}.sorted { $0.lastUse < $1.lastUse }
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

	private func url(of entry: EntryID, in section: Section) -> URL {
		folder.appending(path: section.server).appending(path: section.store).appending(path: "\(entry)", directoryHint: .isDirectory)
	}
}
