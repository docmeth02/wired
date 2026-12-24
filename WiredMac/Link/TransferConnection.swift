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
	enum Completion {
		/// The server has received everything and closed the connection.
		case confirmed
		/// Everything was sent, but the server did not react.
		case unconfirmed
	}

	private static let timeout: TimeInterval = 30
	private static let blockSize = 16 * 1024

	let address: ServerAddress
	let fingerprint: String
	let progress = TransferProgress()

	private let socket = Socket()

	/// Writes `count` bytes to a file. If the task is cancelled, what has arrived stays in the file.
	func receive(_ count: UInt64, with ticket: TransferTicket, into file: LocalFile) async throws {
		try await run {
			try claim(ticket)

			var rest = count

			while rest > 0 {
				guard let data = try socket.read(atMost: Int(min(rest, UInt64(Self.blockSize))), timeout: Self.timeout) else {
					throw LinkError.closedByServer
				}

				try file.write(data)
				progress.add(data.count)
				rest -= UInt64(data.count)
			}
		}
	}

	/// Sends `count` bytes of a file, from its current position.
	func send(_ count: UInt64, with ticket: TransferTicket, from file: LocalFile) async throws -> Completion {
		try await run {
			try claim(ticket)

			var rest = count

			while rest > 0 {
				let data = try file.read(atMost: Int(min(rest, UInt64(Self.blockSize))))

				try socket.write(data, timeout: Self.timeout)
				progress.add(data.count)
				rest -= UInt64(data.count)
			}

			return waitForEnd()
		}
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

	/// The server closes the connection as soon as it has everything. What is still on its way could be lost otherwise.
	private func waitForEnd() -> Completion {
		do {
			while let data = try socket.read(timeout: Self.timeout) {
				guard !data.isEmpty else { break }
			}

			return .confirmed
		} catch {
			return .unconfirmed
		}
	}
}
