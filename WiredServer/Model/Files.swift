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
		information(at: path) != nil
	}

	struct Information {
		enum Kind {
			case file, folder, other
		}

		let kind: Kind
		let size: UInt64
	}

	/// Of a link itself unless it is followed. `nil` if nothing is there, or nobody may know it.
	static func information(at path: String, followsLinks: Bool = false) -> Information? {
		var information = Darwin.stat()

		guard (followsLinks ? stat(path, &information) : lstat(path, &information)) == 0 else { return nil }

		let kind: Information.Kind = switch information.st_mode & S_IFMT {
		case S_IFREG: .file
		case S_IFDIR: .folder
		default: .other
		}

		return Information(kind: kind, size: UInt64(information.st_size))
	}

	static func isFolder(_ path: String) -> Bool {
		information(at: path, followsLinks: true)?.kind == .folder
	}

	/// Why what is there can't be reached, or `nil`.
	static func error(at path: String) -> Int32? {
		var information = Darwin.stat()

		return stat(path, &information) == 0 ? nil : errno
	}

	static func isReadable(_ path: String) -> Bool { access(path, R_OK) == 0 }
	static func isWritable(_ path: String) -> Bool { access(path, W_OK) == 0 }
	static func isAbsolute(_ path: String) -> Bool { path.hasPrefix("/") }

	/// Without "." and "..", whatever is there.
	static func standardized(_ path: String) -> String { (path as NSString).standardizingPath }

	/// Where something can be put for a moment. Nothing is there yet, and no link is in the path.
	static func temporaryURL() -> URL {
		let folder = FileManager.default.temporaryDirectory

		return ((try? realPath(folder.path)).map { URL(filePath: $0) } ?? folder).appending(path: UUID().uuidString)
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
		var information = Darwin.stat(), otherInformation = Darwin.stat()

		return lstat(path, &information) == 0 && lstat(otherPath, &otherInformation) == 0
			&& information.st_dev == otherInformation.st_dev && information.st_ino == otherInformation.st_ino
	}

	static func volume(of path: String) -> dev_t? {
		var information = Darwin.stat()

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
		var information = Darwin.stat(), folderInformation = Darwin.stat()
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

	/// The folders in which people keep their files. What is in others belongs to the system.
	static var foldersForDocuments: [String] { [resolved(NSHomeDirectory()), "/Users/Shared", "/Volumes"] }

	/// Whether programs keep their files in a folder with this name, also if it is in one of those.
	static func isForPrograms(_ name: some StringProtocol) -> Bool { name.lowercased() == "library" }

	// MARK: - Changing

	/// Nobody else can see what is in it. Fails if something is there.
	static func createPrivateFolder(_ path: String, withParents: Bool = false) throws {
		try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: withParents, attributes: [.posixPermissions: 0o700])
	}

	static func createFolder(_ path: String) throws {
		try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
	}

	/// Nobody else can read it.
	static func createPrivateFile(_ path: String, _ contents: Data) throws {
		guard FileManager.default.createFile(atPath: path, contents: contents, attributes: [.posixPermissions: 0o600]) else {
			throw FileError.unwritable(path, errno)
		}
	}

	/// An empty one.
	static func removeFolder(_ path: String) -> Bool { rmdir(path) == 0 }

	/// Gives a file a second name. Folders have only one, and so do files on some volumes.
	static func link(_ path: String, to newPath: String) -> Bool { Darwin.link(path, newPath) == 0 }

	/// At once, so that something is there at any moment. What was there is gone.
	static func replace(_ path: String, with otherPath: String) throws {
		guard Darwin.rename(otherPath, path) == 0 else { throw moveError(path) }
	}

	/// Each gets the name of the other, at once. Not every volume can do this.
	static func exchange(_ path: String, with otherPath: String) -> Bool {
		renamex_np(otherPath, path, UInt32(RENAME_SWAP)) == 0
	}

	/// Of a folder, for one program at a time. It ends with the process as well.
	struct Lock {
		private let descriptor: Int32

		/// `nil` if another program has it, unless this waits.
		init?(_ folder: String, waits: Bool) {
			descriptor = open(folder, O_RDONLY | O_CLOEXEC)

			guard descriptor >= 0, flock(descriptor, waits ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else {
				close(descriptor)

				return nil
			}
		}

		func unlock() {
			close(descriptor)
		}
	}

	/// Another one after the computer was started again.
	static var bootSession: String {
		var session = [UInt8](repeating: 0, count: 64)
		var size = session.count

		sysctlbyname("kern.bootsessionuuid", &session, &size, nil, 0)

		return String(decoding: session.prefix { $0 != 0 }, as: UTF8.self)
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
			if information(at: path + "/" + name)?.kind == .folder {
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
