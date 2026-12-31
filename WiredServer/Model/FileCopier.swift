import CryptoKit
import Foundation
import WiredServerModel

/// Copies files and finds out their checksums, tells how far it is, and stops when it is cancelled. It never follows a link
/// and never replaces anything.
struct FileCopier: Sendable {
	struct Contents: Equatable, Sendable {
		var size: UInt64 = 0
		var checksum = ""
	}

	/// In bytes.
	let progress: Progress

	private static let chunkSize = 1 << 20

	/// Only what this user can read, and nobody else.
	func copyPrivately(_ path: String, to newPath: String) throws -> Contents {
		let source = try open(path)

		defer { close(source) }

		let target = try create(newPath)

		defer { close(target) }

		return try write(source, to: target, at: newPath)
	}

	/// With its date, permissions and what the Finder knows about it. The copy takes no space if the volume can do that.
	func copyWithAttributes(_ path: String, to newPath: String) throws -> Contents {
		let source = try open(path)

		defer { close(source) }

		if fclonefileat(source, AT_FDCWD, newPath, UInt32(CLONE_NOOWNERCOPY)) == 0 {
			let target = try open(newPath, isNew: true)

			defer { close(target) }

			// Otherwise nobody could delete it again.
			fchflags(target, 0)
			Self.removeAccessList(of: target)

			let contents = try read(target, at: newPath) { _ in }

			try setPermissions(of: target, like: source, at: newPath)

			return contents
		}

		let target = try create(newPath)

		defer { close(target) }

		let contents = try write(source, to: target, at: newPath)

		// Not every volume has them.
		fcopyfile(source, target, nil, copyfile_flags_t(COPYFILE_XATTR))
		try setPermissions(of: target, like: source, at: newPath)

		return contents
	}

	/// Those of a folder, after everything is in it.
	func copyAttributes(ofFolder path: String, to newPath: String) throws {
		let target = try open(newPath, isFolder: true, isNew: true)

		defer {
			// The names in it, also if the old folder is gone. Not every volume can do this for a folder.
			fsync(target)
			close(target)
		}

		let source = try open(path, isFolder: true)

		defer { close(source) }

		fcopyfile(source, target, nil, copyfile_flags_t(COPYFILE_XATTR))
		try setPermissions(of: target, like: source, at: newPath)
	}

	/// What a file contains, without copying it.
	func contents(of path: String) throws -> Contents {
		let source = try open(path)

		defer { close(source) }

		return try read(source, at: path) { _ in }
	}

	/// A small file, which can't be another one afterwards.
	func data(of path: String) throws -> (data: Data, contents: Contents) {
		let source = try open(path)
		var data = Data()

		defer { close(source) }

		let contents = try read(source, at: path) { data.append(contentsOf: $0) }

		return (data, contents)
	}

	/// The path of something old must be a real one, as a link anywhere in it is refused.
	private func open(_ path: String, isFolder: Bool = false, isNew: Bool = false) throws -> Int32 {
		let descriptor = Darwin.open(path, O_RDONLY | (isNew ? O_NOFOLLOW : O_NOFOLLOW_ANY) | O_NONBLOCK | O_CLOEXEC)
		var information = stat()

		guard descriptor >= 0 else { throw FileError.unreadable(path, errno) }

		guard fstat(descriptor, &information) == 0, information.st_mode & S_IFMT == (isFolder ? S_IFDIR : S_IFREG) else {
			close(descriptor)

			throw FileError.unreadable(path, isFolder ? ENOTDIR : EFTYPE)
		}

		return descriptor
	}

	private func create(_ path: String) throws -> Int32 {
		let descriptor = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)

		guard descriptor >= 0 else { throw FileError.unwritable(path, errno) }

		return descriptor
	}

	private func write(_ source: Int32, to target: Int32, at path: String) throws -> Contents {
		let contents = try read(source, at: path) { bytes in
			var rest = bytes

			while !rest.isEmpty {
				let count = Darwin.write(target, rest.baseAddress, rest.count)

				guard count > 0 || errno == EINTR else { throw FileError.unwritable(path, errno) }

				rest = UnsafeRawBufferPointer(rebasing: rest.dropFirst(max(count, 0)))
			}
		}

		// The disk itself writes everything when the last file is complete.
		guard fsync(target) == 0 else { throw FileError.unwritable(path, errno) }

		return contents
	}

	private func read(_ source: Int32, at path: String, _ use: (UnsafeRawBufferPointer) throws -> Void) throws -> Contents {
		let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.chunkSize, alignment: 16)
		var hash = SHA256(), size: UInt64 = 0

		defer { buffer.deallocate() }

		while true {
			if progress.isCancelled { throw CancellationError() }

			let count = Darwin.read(source, buffer.baseAddress, buffer.count)

			if count < 0, errno == EINTR { continue }

			guard count >= 0 else { throw FileError.unreadable(path, errno) }

			if count == 0 { break }

			let bytes = UnsafeRawBufferPointer(rebasing: buffer[..<count])

			hash.update(bufferPointer: bytes)
			try use(bytes)
			size += UInt64(count)
			progress.completedUnitCount += Int64(count)
		}

		return Contents(size: size, checksum: hash.finalize().map { String(format: "%02x", $0) }.joined())
	}

	/// Without those that let a program run as somebody else. This user must be able to delete it again.
	private func setPermissions(of target: Int32, like source: Int32, at path: String) throws {
		var information = stat()

		guard fstat(source, &information) == 0 else { throw FileError.unwritable(path, errno) }

		let isFolder = information.st_mode & S_IFMT == S_IFDIR
		var times = [information.st_atimespec, information.st_mtimespec]

		// Not every volume has permissions.
		fchmod(target, information.st_mode & 0o777 | (isFolder ? 0o700 : 0o600))
		futimens(target, &times)
	}

	private static func removeAccessList(of descriptor: Int32) {
		guard let list = acl_init(0) else { return }

		acl_set_fd(descriptor, list)
		acl_free(UnsafeMutableRawPointer(list))
	}
}

/// What went wrong with which file.
enum FileError: LocalizedError {
	case unreadable(String, Int32)
	case unwritable(String, Int32)

	var errorDescription: String? {
		switch self {
		case .unreadable(let path, _): String(localized: "Could not read “\(path)”")
		case .unwritable(let path, _): String(localized: "Could not create “\(path)”")
		}
	}

	var recoverySuggestion: String? {
		switch self {
		case .unreadable(_, let code), .unwritable(_, let code): String(cString: strerror(code))
		}
	}
}
