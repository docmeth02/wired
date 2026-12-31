import Foundation
import WiredServerModel

/// What is needed to move files safely, and to find out where they are.
enum Files {
	/// A link stays one: what it leads to is replaced. The end of the path may not exist.
	static func resolved(_ path: String) -> String {
		var folder = path, names: [String] = []

		// Otherwise, no link in it would be resolved.
		while !exists(folder), folder.count > 1 {
			names.insert((folder as NSString).lastPathComponent, at: 0)
			folder = (folder as NSString).deletingLastPathComponent
		}

		return names.reduce((folder as NSString).resolvingSymlinksInPath) { ($0 as NSString).appendingPathComponent($1) }
	}

	/// Without any link. There must be something.
	static func realPath(_ path: String) throws -> String {
		guard let real = realpath(path, nil) else { throw FileError.unreadable(path, errno) }

		defer { free(real) }

		return String(cString: real)
	}

	static func exists(_ path: String) -> Bool {
		var information = stat()

		return lstat(path, &information) == 0
	}

	/// Why what is there can't be reached, or `nil`.
	static func error(at path: String) -> Int32? {
		var information = Darwin.stat()

		return stat(path, &information) == 0 ? nil : errno
	}

	/// The upper octet of kIsAlias in Finder.h, which Swift can't import.
	private static let isAliasFlag: UInt8 = 0x80

	/// Whether the Finder and the server take a file for one that leads to another, like a link.
	static func isAlias(_ path: String) -> Bool {
		var information = [UInt8](repeating: 0, count: 32)

		return getxattr(path, XATTR_FINDERINFO_NAME, &information, information.count, 0, XATTR_NOFOLLOW) > 8 && information[8] & isAliasFlag != 0
	}

	/// Whether it is part of another file, on a volume that has no attributes.
	static func isAttributes(_ name: String) -> Bool {
		name.hasPrefix("._")
	}

	/// Whether the volume has attributes. On others, the system keeps those of a file in a second one.
	static func hasAttributes(_ path: String) -> Bool {
		struct Answer {
			var length: UInt32 = 0
			var capabilities = vol_capabilities_attr_t()
		}

		var request = attrlist(), answer = Answer()

		request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
		request.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)

		return getattrlist(path, &request, &answer, MemoryLayout<Answer>.size, 0) == 0
			&& answer.capabilities.capabilities.1 & UInt32(VOL_CAP_INT_EXTENDED_ATTR) != 0
	}

	/// All names in a folder. FileManager doesn't tell those that belong to attributes, whatever the volume is.
	static func names(in folder: String) throws -> [String] {
		guard let directory = opendir(folder) else { throw FileError.unreadable(folder, errno) }

		defer { closedir(directory) }

		var names: [String] = []

		errno = 0

		while let entry = readdir(directory) {
			let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }

			if name != ".", name != ".." { names.append(name) }

			errno = 0
		}

		guard errno == 0 else { throw FileError.unreadable(folder, errno) }

		return names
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

	/// Whether it is there, and not on the disk with the system.
	static func isOnOtherVolume(_ path: String) -> Bool {
		var information = statfs()

		guard statfs(path, &information) == 0 else { return false }

		let mountPoint = withUnsafeBytes(of: &information.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }

		return !["/", "/System/Volumes/Data"].contains(mountPoint)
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

	/// With everything in it, also if somebody has taken the permission to change it from themselves.
	static func removeTree(_ path: String) throws {
		if (try? FileManager.default.removeItem(atPath: path)) != nil || !exists(path) { return }

		lchmod(path, 0o700)

		for name in try FileManager.default.subpathsOfDirectory(atPath: path) {
			var information = stat()

			if lstat(path + "/" + name, &information) == 0, information.st_mode & S_IFMT == S_IFDIR {
				chmod(path + "/" + name, 0o700)
			}
		}

		do {
			try FileManager.default.removeItem(atPath: path)
		} catch {
			throw WCErrorWithDescription(String(localized: "Could not delete “\(path)”"), error.localizedDescription)
		}
	}

	/// Before something is written there. A volume that doesn't say how much is free finds out by itself.
	static func checkSpace(for size: UInt64, at path: String) throws {
		var information = statfs()

		guard statfs(path, &information) == 0 else { return }

		let available = information.f_bavail * UInt64(information.f_bsize)

		guard size <= available else {
			throw WCErrorWithDescription(String(localized: "There is not enough space in “\(path)”"),
				String(localized: "\(formatted(size)) are needed, and \(formatted(available)) are free."))
		}
	}

	static func formatted(_ size: UInt64) -> String {
		Int64(clamping: size).formatted(.byteCount(style: .file))
	}

	/// Whether a copy from one folder to the other takes no space.
	static func canClone(from path: String, to otherPath: String) -> Bool {
		volume(of: path) == volume(of: otherPath)
			&& (try? URL(filePath: path).resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning == true
	}
}
