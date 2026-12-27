import Foundation
import os

/// An encrypted connection to a server whose certificate has been checked.
///
/// Reading and writing happen on threads of their own. `messages` is meant for one reader; if that is slow, the
/// server has to wait.
final class Link: Sendable {
	typealias Messages = AsyncMapSequence<AsyncThrowingStream<Void, any Error>, [ServerMessage]>

	let security: LinkSecurity
	/// Whether the server was not known before, so that its certificate is trusted from now on.
	let isNewServer: Bool

	/// After how many intervals without any data the connection counts as lost.
	private static let maximumSilentIntervals = 3

	/// All messages that are waiting at a time, because handling them together is much faster.
	/// Ends after `close()`, and throws a `LinkError` if the connection ends in another way.
	let messages: Messages

	private let writer: LinkWriter
	private let inbox: Inbox
	private let keepAlive: Task<Void, Never>

	/// Connects to a server. Throws `LinkError.certificateChanged` if the server had another certificate before.
	///
	/// Until the certificate has been checked, nothing is sent and nothing received is processed.
	static func open(_ address: ServerAddress, certificates: CertificateStore,
		pingInterval: Duration = .seconds(60)) async throws -> Link {
		let socket = Socket()
		let security = try await withTaskCancellationHandler {
			try await runInThread { try socket.connect(to: address) }
		} onCancel: {
			socket.close()
		}

		// Whoever has cancelled the attempt doesn't trust the server yet.
		try Task.checkCancellation()

		let isNewServer = try await certificates.check(security.fingerprint, of: address)

		try Task.checkCancellation()

		return Link(socket: socket, security: security, isNewServer: isNewServer, pingInterval: pingInterval)
	}

	private init(socket: Socket, security: LinkSecurity, isNewServer: Bool, pingInterval: Duration) {
		let inbox = Inbox()
		let writer = LinkWriter(socket: socket)

		self.security = security
		self.isNewServer = isNewServer
		self.writer = writer
		self.inbox = inbox
		messages = inbox.arrivals.map { inbox.takeAll() }

		keepAlive = Task {
			// A server may be busy with something else than the ping, but then it sends that.
			// The first interval is over before the first ping.
			var silentIntervals = -1

			while (try? await Task.sleep(for: pingInterval)) != nil {
				silentIntervals = inbox.isServerAlive() ? 0 : silentIntervals + 1

				if silentIntervals == Self.maximumSilentIntervals {
					inbox.close(LinkError.lost(String(localized: "The server did not answer in time.")))
					writer.close()

					return
				}

				writer.sendKeepAlive()
			}
		}

		Thread.detachNewThread {
			Self.read(from: socket, writer: writer, into: inbox)
		}
	}

	deinit {
		close()
	}

	/// Sends commands in the order of the calls, without waiting. Only servers for Wired 1.2 know tags.
	func send(_ command: Command, tag: Tag? = nil) {
		writer.send(command, tag: tag)
	}

	/// Closes the connection after what has already been sent.
	func close() {
		keepAlive.cancel()
		inbox.close()
		writer.close()
	}

	private static func read(from socket: Socket, writer: LinkWriter, into inbox: Inbox) {
		var splitter = MessageSplitter()

		defer {
			writer.close()
		}

		do {
			while let data = try socket.read() {
				inbox.noteData()

				let received = splitter.append(data)
				let messages = received.compactMap(ServerMessage.init).filter { message in
					message != .pong || writer.receivedPong()
				}

				for case .agreement(let agreement?) in messages {
					splitter.maximumLength = agreement.parameters.messageLength
				}

				guard inbox.add(messages, size: received.reduce(0) { $0 + $1.count }) else { return }
			}

			inbox.close(LinkError.closedByServer)
		} catch {
			inbox.close(error)
		}
	}
}

/// Keeps the messages until the reader takes them. When it is full, the server has to wait.
final class Inbox: Sendable {
	private struct State {
		var messages: [ServerMessage] = []
		/// How many bytes they had.
		var size = 0
		var isClosed = false
		/// Whether anything has arrived since the last look.
		var hasNewData = false

		var isFull: Bool { messages.count >= Inbox.capacity || size >= Inbox.maximumSize }
	}

	private static let capacity = 500
	static let maximumSize = 64 * 1024 * 1024

	/// Has an element whenever there may be messages to take.
	let arrivals: AsyncThrowingStream<Void, any Error>

	private let state = OSAllocatedUnfairLock(initialState: State())
	private let arrival: AsyncThrowingStream<Void, any Error>.Continuation
	private let room = DispatchSemaphore(value: 0)

	init() {
		(arrivals, arrival) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(1))
	}

	/// Adds messages, if necessary after waiting. Returns `false` if nobody will read them.
	func add(_ messages: [ServerMessage], size: Int) -> Bool {
		guard !messages.isEmpty else { return true }

		while true {
			let (isClosed, isFull) = state.withLock { state in
				let isFull = state.isFull

				if !isFull {
					state.messages += messages
					state.size += size
				}

				return (state.isClosed, isFull)
			}

			guard !isClosed else { return false }

			guard isFull else {
				arrival.yield()

				return true
			}

			room.wait()
		}
	}

	func noteData() {
		state.withLock { $0.hasNewData = true }
	}

	/// Whether the server has shown that it is there since the last call. While it has to wait, nobody can know.
	func isServerAlive() -> Bool {
		state.withLock { state in
			defer { state.hasNewData = false }

			return state.hasNewData || state.isFull
		}
	}

	func takeAll() -> [ServerMessage] {
		defer {
			room.signal()
		}

		return state.withLock { state in
			defer {
				state.messages = []
				state.size = 0
			}

			return state.messages
		}
	}

	func close(_ error: LinkError? = nil) {
		state.withLock { $0.isClosed = true }
		arrival.finish(throwing: error)
		room.signal()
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

	func send(_ command: Command, tag: Tag?) {
		if command == .ping {
			sendPing(isKeepAlive: false, tag: tag)
		} else {
			write(command, tag: tag)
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

	private func sendPing(isKeepAlive: Bool, tag: Tag? = nil) {
		// The lock keeps the order of the pings and that of their commands the same.
		pings.withLock { pings in
			pings.append(isKeepAlive)
			write(.ping, tag: tag)
		}
	}

	private func write(_ command: Command, tag: Tag?) {
		queue.async { [socket] in
			socket.write(tag.map(command.encoded(with:)) ?? command.encoded)
		}
	}
}
