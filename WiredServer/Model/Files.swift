import Foundation
import WiredServerModel

/// What is needed to move files safely, and to find out where they are.
enum Files {
	/// A link stays one: what it leads to is replaced.
	static func resolved(_ path: String) -> String {
		(path as NSString).resolvingSymlinksInPath
	}

	static func exists(_ path: String) -> Bool {
		var information = stat()

		return lstat(path, &information) == 0
	}

	/// This path, with a number if there is something already.
	static func freePath(_ path: String) -> String {
		var freePath = path
		var number = 2

		while exists(freePath) {
			freePath = "\(path) \(number)"
			number += 1
		}

		return freePath
	}

	/// Files that are moved must be on the disk before, in case that the power fails.
	static func synchronize(_ path: String) throws {
		let descriptor = open(path, O_RDONLY | O_CLOEXEC)

		defer { close(descriptor) }

		guard descriptor >= 0, fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else {
			throw WCErrorWithDescription(String(localized: "Could not create “\(path)”"), String(cString: strerror(errno)))
		}
	}

	/// Whether both are names of the same file.
	static func isSame(_ path: String, _ otherPath: String) -> Bool {
		var information = stat(), otherInformation = stat()

		return lstat(path, &information) == 0 && lstat(otherPath, &otherInformation) == 0
			&& information.st_dev == otherInformation.st_dev && information.st_ino == otherInformation.st_ino
	}

	static func volume(of path: String) -> dev_t? {
		var information = stat()

		return stat(path, &information) == 0 ? information.st_dev : nil
	}

	/// Whether it is this folder, or somewhere in it, whatever the name of the folder is. The path itself may not exist.
	static func isInside(_ path: String, _ folder: String) -> Bool {
		var information = stat(), folderInformation = stat()
		var path = resolved(path)

		guard stat(folder, &folderInformation) == 0 else { return path == folder || path.hasPrefix(folder + "/") }

		while true {
			if stat(path, &information) == 0, information.st_dev == folderInformation.st_dev, information.st_ino == folderInformation.st_ino {
				return true
			}

			let parent = (path as NSString).deletingLastPathComponent

			if parent == path || parent.isEmpty { return false }

			path = parent
		}
	}

	/// Never replaces anything.
	static func rename(_ path: String, to newPath: String) throws {
		if renamex_np(path, newPath, UInt32(RENAME_EXCL)) == 0 { return }

		// Not every volume knows this.
		if errno == ENOTSUP, !exists(newPath), Darwin.rename(path, newPath) == 0 { return }

		throw moveError(path)
	}

	static func moveError(_ path: String) -> any Error {
		let reason = String(cString: strerror(errno))

		return WCErrorWithDescription(String(localized: "Could not move “\(path)”"), reason)
	}
}
