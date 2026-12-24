import Foundation
import os

/// An encrypted connection to a server whose certificate has been checked.
///
/// Reading and writing happen on threads of their own. `messages` is meant for one reader; if that is slow, the
/// server has to wait.
final class Link: Sendable {
	typealias Messages = AsyncMapSequence<AsyncThrowingStream<ServerMessage, any Error>, ServerMessage>

	private static let waitingMessages = 100

	let fingerprint: String

	/// Ends after `close()`, and throws a `LinkError` if the connection ends in another way.
	let messages: Messages

	private let writer: LinkWriter
	private let incoming: AsyncThrowingStream<ServerMessage, any Error>.Continuation
	private let room: DispatchSemaphore
	private let keepAlive: Task<Void, Never>

	/// Connects to a server. Throws `LinkError.certificateChanged` if the server had another certificate before.
	///
	/// Until the certificate has been checked, nothing is sent and nothing received is processed.
	static func open(_ address: ServerAddress, certificates: CertificateStore,
		pingInterval: Duration = .seconds(60)) async throws -> Link {
		let socket = Socket()
		let fingerprint = try await withTaskCancellationHandler {
			try await runInThread { try socket.connect(to: address) }
		} onCancel: {
			socket.close()
		}

		try await certificates.check(fingerprint, of: address)
		try Task.checkCancellation()

		return Link(socket: socket, fingerprint: fingerprint, pingInterval: pingInterval)
	}

	private init(socket: Socket, fingerprint: String, pingInterval: Duration) {
		let (stream, incoming) = AsyncThrowingStream<ServerMessage, any Error>.makeStream()
		let room = DispatchSemaphore(value: 0)
		let writer = LinkWriter(socket: socket)

		for _ in 0..<Self.waitingMessages {
			room.signal()
		}

		self.fingerprint = fingerprint
		self.writer = writer
		self.incoming = incoming
		self.room = room

		messages = stream.map { message in
			room.signal()

			return message
		}

		keepAlive = Task {
			while (try? await Task.sleep(for: pingInterval)) != nil {
				writer.sendKeepAlive()
			}
		}

		Thread.detachNewThread {
			Self.read(from: socket, writer: writer, into: incoming, room: room)
		}
	}

	deinit {
		close()
	}

	/// Sends commands in the order of the calls, without waiting.
	func send(_ command: Command) {
		writer.send(command)
	}

	/// Closes the connection after what has already been sent.
	func close() {
		keepAlive.cancel()
		incoming.finish()
		room.signal()
		writer.close()
	}

	private static func read(from socket: Socket, writer: LinkWriter,
		into incoming: AsyncThrowingStream<ServerMessage, any Error>.Continuation, room: DispatchSemaphore) {
		var splitter = MessageSplitter()

		defer {
			writer.close()
		}

		do {
			while let data = try socket.read() {
				for message in splitter.append(data).compactMap(ServerMessage.init) {
					if message == .pong && !writer.receivedPong() {
						continue
					}

					room.wait()

					if case .terminated = incoming.yield(message) {
						return
					}
				}
			}

			incoming.finish(throwing: LinkError.closedByServer)
		} catch {
			incoming.finish(throwing: error)
		}
	}
}

/// Writes the commands one after the other, so that a slow server blocks nothing else.
private final class LinkWriter: Sendable {
	private static let closeTimeout = 5.0

	private let socket: Socket
	private let queue = DispatchQueue(label: "com.zanka.WiredMac.LinkWriter")

	/// For every ping that has no reply yet, whether it was sent only to keep the connection alive.
	private let pings = OSAllocatedUnfairLock(initialState: [Bool]())

	init(socket: Socket) {
		self.socket = socket
	}

	func send(_ command: Command) {
		if command == .ping {
			sendPing(isKeepAlive: false)
		} else {
			write(command)
		}
	}

	func sendKeepAlive() {
		sendPing(isKeepAlive: true)
	}

	/// Returns whether the reply belongs to a ping of the user of the link. The server replies in order.
	func receivedPong() -> Bool {
		pings.withLock { !$0.isEmpty && !$0.removeFirst() }
	}

	func close() {
		queue.async { [socket] in
			socket.close()
		}

		// A server that does not read must not delay this forever.
		DispatchQueue.global().asyncAfter(deadline: .now() + Self.closeTimeout) { [socket] in
			socket.close()
		}
	}

	private func sendPing(isKeepAlive: Bool) {
		// The lock keeps the order of the pings and that of their commands the same.
		pings.withLock { pings in
			pings.append(isKeepAlive)
			write(.ping)
		}
	}

	private func write(_ command: Command) {
		queue.async { [socket] in
			socket.write(command.encoded)
		}
	}
}

/// Runs blocking work in a thread of its own. If the task is cancelled, this returns at once and drops the result.
private func runInThread<Result: Sendable>(_ work: @escaping @Sendable () throws -> Result) async throws -> Result {
	let results = AsyncThrowingStream<Result, any Error> { continuation in
		Thread.detachNewThread {
			do {
				continuation.yield(try work())
				continuation.finish()
			} catch {
				continuation.finish(throwing: error)
			}
		}
	}

	for try await result in results {
		return result
	}

	throw CancellationError()
}
