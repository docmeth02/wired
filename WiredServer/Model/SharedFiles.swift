import Foundation
import WiredServerModel

/// What is in the folder that the server shares.
struct SharedFiles {
	/// Everything in it by its path in there, a folder before what is in it.
	private(set) var entries: [(path: String, size: UInt64?)] = []
	/// Links and aliases, which could lead to anything, what this user can't read, so the server can't share it either, and files
	/// with names that belong to the attributes of others on some volumes.
	private(set) var leftOut = 0

	/// In bytes.
	var size: UInt64 {
		entries.reduce(0) { $0 + ($1.size ?? 0) }
	}

	/// The path must be a real one. The data folder may be in it if somebody shares the home folder, and is not a part of it.
	init(in folder: String, isCancelled: () -> Bool = { false }) throws {
		let dataPath = Files.resolved(WCDataPath()), hasAttributes = Files.hasAttributes(folder)
		var folders = [""]

		while let parent = folders.popLast() {
			let names: [String]

			do {
				names = try Files.names(in: folder + "/" + parent)
			} catch {
				if parent.isEmpty { throw error }

				leftOut += try Self.countLeftOut(folder + "/" + parent)

				continue
			}

			if !parent.isEmpty {
				entries.append((parent, nil))
			}

			let others = hasAttributes ? [] : Set(names)

			for name in names {
				let path = parent.isEmpty ? name : parent + "/" + name
				if isCancelled() { throw CancellationError() }

				guard let information = Files.information(at: folder + "/" + path) else {
					// The server may have deleted or renamed it meanwhile. A name that is no text has changed when it was read,
					// so nothing is found under it.
					if !Self.isGone(folder + "/" + path) || name.unicodeScalars.contains("\u{FFFD}") {
						leftOut += try Self.countLeftOut(folder + "/" + path)
					}

					continue
				}

				if Files.isAttributes(name) {
					// The copy of the other file has them already.
					if !others.contains(String(name.dropFirst(2))) { leftOut += 1 }

					continue
				}

				switch information.kind {
				case .file where Files.isReadable(folder + "/" + path) && !Files.isAlias(folder + "/" + path): entries.append((path, information.size))
				case .folder where !Files.isSame(folder + "/" + path, dataPath): folders.append(path)
				case .folder: break
				default: leftOut += try Self.countLeftOut(folder + "/" + path)
				}
			}
		}
	}

	/// 1 for a file or folder that is not in the backup. Without the type of a folder that has one, there is no backup.
	static func countLeftOut(_ path: String) throws -> Int {
		guard protects(path), !isGone(path) else { return 1 }

		throw WCErrorWithDescription(String(localized: "“\(path)” can’t be backed up"),
			String(localized: "It says what type the folder has, and without it, everybody could see what is in a drop box after a restore. If it is a link, put what it leads to in its place. Otherwise, check whether you have permission to read it. Then try again, or make the backup without the shared files."))
	}

	/// Not if it only can't be reached.
	private static func isGone(_ path: String) -> Bool {
		!Files.exists(path) && [ENOENT, ENOTDIR].contains(Files.error(at: path))
	}

	/// Whether it says what type a folder has, such as that of a drop box, or is what this is in.
	static func protects(_ path: String) -> Bool {
		let path = path.lowercased()

		return path.hasSuffix("/.wired") || path.hasSuffix("/.wired/type")
	}
}
