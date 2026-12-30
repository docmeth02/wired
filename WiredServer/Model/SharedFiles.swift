import Foundation
import WiredServerModel

/// What is in the folder that the server shares.
struct SharedFiles {
	/// Everything in it by its path in there, a folder before what is in it.
	private(set) var entries: [(path: String, size: UInt64?)] = []
	/// Links and aliases, which could lead to anything, and what this user can't read, so the server can't share it either.
	private(set) var leftOut = 0

	/// In bytes.
	var size: UInt64 {
		entries.reduce(0) { $0 + ($1.size ?? 0) }
	}

	/// The path must be a real one. The data folder may be in it if somebody shares the home folder, and is not a part of it.
	init(in folder: String, isCancelled: () -> Bool = { false }) throws {
		let dataPath = Files.resolved(WCDataPath())
		var folders = [""]

		while let parent = folders.popLast() {
			let names: [String]

			do {
				// The copy of a file has its attributes, also from a volume that keeps them in a file of their own.
				names = try FileManager.default.contentsOfDirectory(atPath: folder + "/" + parent).filter { !Files.isAttributes($0) }
			} catch {
				if parent.isEmpty { throw error }

				try leaveOut(folder + "/" + parent)

				continue
			}

			if !parent.isEmpty {
				entries.append((parent, nil))
			}

			for name in names {
				let path = parent.isEmpty ? name : parent + "/" + name
				var information = stat()

				if isCancelled() { throw CancellationError() }

				// The server may have deleted or renamed it meanwhile.
				guard lstat(folder + "/" + path, &information) == 0 else { continue }

				switch information.st_mode & S_IFMT {
				case S_IFREG where access(folder + "/" + path, R_OK) == 0 && !Files.isAlias(folder + "/" + path): entries.append((path, UInt64(information.st_size)))
				case S_IFDIR where !Files.isSame(folder + "/" + path, dataPath): folders.append(path)
				case S_IFDIR: break
				default: try leaveOut(folder + "/" + path)
				}
			}
		}
	}

	private mutating func leaveOut(_ path: String) throws {
		if Self.protects(path), Files.exists(path) { throw Self.missingProtection(path) }

		leftOut += 1
	}

	/// Whether it says what type a folder has, such as that of a drop box, or is what this is in.
	static func protects(_ path: String) -> Bool {
		let path = path.lowercased()

		return path.hasSuffix("/.wired") || path.hasSuffix("/.wired/type")
	}

	static func missingProtection(_ path: String) -> any Error {
		WCErrorWithDescription(String(localized: "“\(path)” can’t be backed up"),
			String(localized: "It says what type the folder has, and without it, everybody could see what is in a drop box after a restore. If it is a link, put what it leads to in its place. Then try again, or make the backup without the shared files."))
	}
}
