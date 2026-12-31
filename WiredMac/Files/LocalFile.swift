import CryptoKit
import Foundation

/// What compares a file on this computer with one on the server.
struct FileInfo: Equatable, Sendable {
	var size: UInt64
	/// That of the beginning only.
	var checksum: String
}

/// An open file on this computer.
final class LocalFile: Sendable {
	/// Servers and clients compare this much of a file before they continue a transfer.
	static let checksumLength = 1024 * 1024

	/// Differs after the file was changed, also where its checksum doesn't show it.
	struct Version: Equatable, Sendable {
		var info: FileInfo
		var modificationDate: Date
	}

	let url: URL
	private let descriptor: Int32

	/// Opens a file to read it.
	convenience init(reading url: URL) throws {
		try self.init(url, flags: O_RDONLY)
	}

	/// Opens or creates a file to continue it at an offset. No part of the path may be a link.
	convenience init(writing url: URL, from offset: UInt64) throws {
		try self.init(url, flags: O_RDWR | O_CREAT | O_NOFOLLOW_ANY)

		guard ftruncate(descriptor, off_t(offset)) == 0 else { throw TransferError.system(url) }

		try seek(to: offset)
	}

	private init(_ url: URL, flags: Int32) throws {
		// Opening a pipe would wait otherwise.
		descriptor = open(url.path, flags | O_NONBLOCK | O_CLOEXEC, 0o666)
		self.url = url

		guard descriptor >= 0 else { throw TransferError.system(url) }

		var status = stat()

		guard fstat(descriptor, &status) == 0 else { throw TransferError.system(url) }

		guard status.st_mode & S_IFMT == S_IFREG else {
			throw TransferError.notAccessible(url.path, reason: String(localized: "Not a regular file"))
		}
	}

	deinit {
		if descriptor >= 0 {
			Darwin.close(descriptor)
		}
	}

	var size: UInt64 {
		get throws { UInt64(try status.st_size) }
	}

	private var status: stat {
		get throws {
			var status = stat()

			guard fstat(descriptor, &status) == 0 else { throw TransferError.system(url) }

			return status
		}
	}

	func seek(to offset: UInt64) throws {
		guard lseek(descriptor, off_t(offset), SEEK_SET) >= 0 else { throw TransferError.system(url) }
	}

	/// Returns at least one byte. It is an error if there is none.
	func read(atMost maximumCount: Int) throws -> Data {
		var data = Data(count: maximumCount)
		let count = data.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }

		guard count >= 0 else { throw TransferError.system(url) }
		guard count > 0 else { throw TransferError.fileChanged(url.lastPathComponent) }

		return data.prefix(count)
	}

	func write(_ data: Data) throws {
		var rest = data[...]

		while !rest.isEmpty {
			let count = rest.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }

			guard count > 0 else { throw TransferError.system(url) }

			rest = rest.dropFirst(count)
		}
	}

	/// The SHA-1 checksum of the beginning, as the protocol wants it.
	func checksum() throws -> String {
		var rest = try min(size, UInt64(Self.checksumLength))
		var hash = Insecure.SHA1()

		try seek(to: 0)

		while rest > 0 {
			let data = try read(atMost: Int(rest))

			hash.update(data: data)
			rest -= UInt64(data.count)
		}

		return hash.finalize().map { String(format: "%02x", $0) }.joined()
	}

	/// The date is read first, so that a change that comes later is noticed.
	func version() throws -> Version {
		let status = try status

		return Version(info: FileInfo(size: UInt64(status.st_size), checksum: try checksum()),
			modificationDate: Date(timeIntervalSince1970: Double(status.st_mtimespec.tv_sec) + Double(status.st_mtimespec.tv_nsec) / 1e9))
	}
}
