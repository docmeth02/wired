import Foundation
import UniformTypeIdentifiers

/// Keeps the last known pictures of members on the disk, for what they have written while they are not online. Each server has a
/// folder of its own, whose files only the user can read.
actor MemberIconCache {
	struct Member: Sendable {
		var login: String
		var icon: Icon
	}

	/// A file, whose name can't be the login.
	private struct Content: Codable {
		var login: String
		var image: Data
	}

	static let usualCount = 500

	private let folder: URL
	private let maximumCount: Int
	private let maximumSize: Int

	/// The limits are for all servers together.
	init(folder: URL, maximumCount: Int = usualCount, maximumSize: Int = 5_000_000) {
		self.folder = folder
		self.maximumCount = maximumCount
		self.maximumSize = maximumSize
	}

	static var usualFolder: URL {
		.applicationCaches.appending(path: "Members", directoryHint: .isDirectory)
	}

	/// The members of a server, the one that was seen last first. What belongs to other data of the server is removed.
	func members(of section: CacheSection) -> [Member] {
		section.removeOthers(in: folder)

		return CachedFile.all(in: section.folder(in: folder)).reversed().compactMap { file in
			guard let data = try? Data(contentsOf: file.url), let content = try? PropertyListDecoder().decode(Content.self, from: data) else { return nil }

			return Icon(content.image).map { Member(login: content.login, icon: $0) }
		}
	}

	/// Remembers the pictures of these members, and forgets those of members who have none.
	func save(_ icons: [String: Icon?], of section: CacheSection) {
		let folder = section.folder(in: folder)
		var hasNewFiles = false

		for (login, icon) in icons {
			let url = folder.appending(path: CacheSection.name(login), directoryHint: .notDirectory)

			if let icon {
				hasNewFiles = save(icon, of: login, to: url) || hasNewFiles
			} else {
				try? FileManager.default.removeItem(at: url)
			}
		}

		if hasNewFiles {
			trim()
		}
	}

	/// Returns whether there is something new on the disk.
	private func save(_ icon: Icon, of login: String, to url: URL) -> Bool {
		let encoder = PropertyListEncoder()

		encoder.outputFormat = .binary

		guard let image = icon.image.file(as: .png), let data = try? encoder.encode(Content(login: login, image: image)) else { return false }

		guard (try? Data(contentsOf: url)) != data else {
			CachedFile.touch(url)

			return false
		}

		// Nobody else gets to the files, also while they are written.
		try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

		guard (try? data.write(to: url, options: .atomic)) != nil else { return false }

		try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

		return true
	}

	/// Removes the oldest ones if there are too many.
	private func trim() {
		let files = CachedFile.all(in: folder)
		var (count, size) = (files.count, files.reduce(0) { $0 + $1.size })

		for file in files where count > maximumCount || size > maximumSize {
			if (try? FileManager.default.removeItem(at: file.url)) != nil {
				(count, size) = (count - 1, size - file.size)
			}
		}
	}
}
