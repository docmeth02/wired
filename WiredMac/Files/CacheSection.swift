import CryptoKit
import Foundation

/// What is kept of a server as long as its stored data is the same.
struct CacheSection: Hashable, Sendable {
	private let server: String
	private let store: String

	/// Something that not all users can see belongs to a `login`.
	init(server: ServerAddress, login: String? = nil, store: String) {
		self.server = Self.name(login.map { "\(server.key)\n\($0)" } ?? server.key)
		self.store = Self.name(store)
	}

	/// The name of a file or folder for any text.
	static func name(_ string: String) -> String {
		SHA256.hash(data: Data(string.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
	}

	func folder(in folder: URL) -> URL {
		folder.appending(path: server).appending(path: store, directoryHint: .isDirectory)
	}

	/// Removes what belongs to other data of the server. Returns whether there was something.
	@discardableResult
	func removeOthers(in folder: URL) -> Bool {
		let folder = folder.appending(path: server)
		let others = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != store }

		for name in others {
			try? FileManager.default.removeItem(at: folder.appending(path: name))
		}

		return !others.isEmpty
	}
}

struct CachedFile {
	var url: URL
	var size: Int
	var lastUse: Date

	/// The files in a folder and those in it, the one that was not used for the longest time first.
	static func all(in folder: URL) -> [CachedFile] {
		let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
		let urls = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))?.compactMap { $0 as? URL } ?? []

		return urls.compactMap { url in
			(try? url.resourceValues(forKeys: keys)).flatMap { values in
				values.isRegularFile == true ? CachedFile(url: url, size: values.fileSize ?? 0, lastUse: values.contentModificationDate ?? .distantPast) : nil
			}
		}.sorted { $0.lastUse < $1.lastUse }
	}

	/// Remembers that a file is used now.
	static func touch(_ url: URL) {
		var (url, values) = (url, URLResourceValues())

		values.contentModificationDate = .now
		try? url.setResourceValues(values)
	}
}

extension URL {
	/// The folder of this application for what it can be without.
	static var applicationCaches: URL {
		cachesDirectory.appending(path: Bundle.main.bundleIdentifier ?? "Wired Client", directoryHint: .isDirectory)
	}
}
