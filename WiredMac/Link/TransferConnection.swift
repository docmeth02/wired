import Foundation
import os

/// Counts what a connection moves, for the main thread to look at from time to time.
final class TransferProgress: Sendable {
	private let count = OSAllocatedUnfairLock(initialState: UInt64(0))

	/// The bytes that were moved.
	var value: UInt64 {
		count.withLock { $0 }
	}

	func add(_ bytes: Int) {
		count.withLock { $0 += UInt64(bytes) }
	}
}

/// What a server says when a transfer can begin.
struct TransferTicket: Equatable, Sendable {
	/// Where the content continues.
	var offset: UInt64
	var hash: String
}

/// Moves the content of one file over an encrypted connection of its own.
///
/// The server must have the same certificate as on the connection where the user has logged in.
struct TransferConnection: Sendable {
	/// What comes after the content that was asked for.
	enum End {
		/// The server has closed the connection.
		case clean
		/// The file has grown.
		case more
		/// The connection was lost, or nothing came for some time.
		case unknown
	}

	private static let timeout: TimeInterval = 30
	private static let endTimeout: TimeInterval = 3
	private static let blockSize = 16 * 1024

	let address: ServerAddress
	let fingerprint: String
	let progress = TransferProgress()

	private let socket = Socket()

	/// Writes `count` bytes to a file, and returns what comes after them. If the task is cancelled, what has arrived stays
	/// in the file.
	func receive(_ count: UInt64, with ticket: TransferTicket, into file: LocalFile) async throws -> End {
		try await run {
			try claim(ticket)
			try read(count) { try file.write($0) }

			do {
				return try socket.read(atMost: 1, timeout: Self.endTimeout) == nil ? .clean : .more
			} catch {
				return .unknown
			}
		}
	}

	/// Returns `count` bytes, and never more.
	func receive(_ count: Int, with ticket: TransferTicket) async throws -> Data {
		try await run {
			var content = Data()

			try claim(ticket)
			try read(UInt64(count)) { content += $0 }

			return content
		}
	}

	/// Sends `count` bytes of a file, from its current position. This can't tell whether all of them have arrived, but it
	/// returns how the connection has ended.
	func send(_ count: UInt64, with ticket: TransferTicket, from file: LocalFile) async throws -> LinkError {
		try await run {
			try claim(ticket)

			var rest = count

			while rest > 0 {
				let data = try file.read(atMost: Int(min(rest, UInt64(Self.blockSize))))

				try write(data)
				rest -= UInt64(data.count)
			}

			waitForEnd()

			return end
		}
	}

	/// This can't tell either whether everything has arrived.
	func send(_ content: Data, with ticket: TransferTicket) async throws {
		try await run {
			try claim(ticket)

			var rest = content

			while !rest.isEmpty {
				try write(rest.prefix(Self.blockSize))
				rest = rest.dropFirst(Self.blockSize)
			}

			waitForEnd()
		}
	}

	/// Tells the server that nothing comes. Otherwise it keeps the ticket for some time, and refuses another one for the file.
	func giveBack(_ ticket: TransferTicket) async throws {
		try await run { try claim(ticket) }
	}

	private func read(_ count: UInt64, into write: (Data) throws -> Void) throws {
		var rest = count

		while rest > 0 {
			guard let data = try socket.read(atMost: Int(min(rest, UInt64(Self.blockSize))), timeout: Self.timeout) else {
				throw end
			}

			try write(data)
			progress.add(data.count)
			rest -= UInt64(data.count)
		}
	}

	private func write(_ data: Data) throws {
		do {
			try socket.write(data, timeout: Self.timeout)
		} catch {
			// The server may have closed the connection before, although it did not have everything.
			waitForEnd(timeout: Self.endTimeout)

			throw socket.isEndedByServer ? .closedByServer : error
		}

		progress.add(data.count)
	}

	/// Whether the server has closed the connection, or it broke.
	private var end: LinkError {
		socket.isEndedByServer ? .closedByServer : .lost(LinkError.closedByServer.failureReason ?? "")
	}

	private func run<Result: Sendable>(_ work: @escaping @Sendable () throws -> Result) async throws -> Result {
		let result = try await runInThread {
			defer { socket.close() }

			return try work()
		} onCancel: {
			socket.close()
		}

		try Task.checkCancellation()

		return result
	}

	private func claim(_ ticket: TransferTicket) throws {
		let security = try socket.connect(to: address)

		guard security.fingerprint == fingerprint else { throw TransferError.otherCertificate }

		try socket.write(Data(Command.transfer(hash: ticket.hash).encoded.utf8), timeout: Self.timeout)
	}

	/// The server closes the connection when it has everything. What is still on its way could be lost otherwise.
	private func waitForEnd(timeout: TimeInterval = timeout) {
		while let data = try? socket.read(timeout: timeout), !data.isEmpty {}
	}
}
