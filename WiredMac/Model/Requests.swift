import Foundation

/// Something that the server is asked for with one or more commands. Everything it says while it carries them out is
/// about this, or for all users.
@MainActor
final class Request {
	enum Purpose {
		case userInfo
		case createChat(invitee: Person)
		case join(Chat)
		case publicUsers
		case news
		/// Something that is only answered if it fails.
		case command(Command)
		case exchange(Exchange)
		/// How long the server takes to answer.
		case measurement(ContinuousClock.Instant, Chat)
	}

	let purpose: Purpose
	/// Whether the answer has come that completes this.
	var isAnswered = false
	/// How many of its commands the server has not ended yet, if it tells that.
	fileprivate var openCommandCount = 0

	init(_ purpose: Purpose) {
		self.purpose = purpose
	}
}

/// Gets to know what the server says about requests.
@MainActor
protocol RequestHandler: AnyObject {
	func receive(_ error: ServerError, about request: Request)
	/// The server has said everything about a request. It may have refused it.
	func finish(_ request: Request)
	/// An error that belongs to no request, but perhaps to a transfer in the queue of the server.
	func receiveStray(_ error: ServerError)
	/// The error of the last request may also have been about a transfer in the queue of the server.
	func receiveDoubtfulFailure()
	/// The server could not begin with an upload in its queue, but doesn't say with which one.
	func receiveQueueFailure()
}

/// Finds out which request the server means.
@MainActor
protocol Requests: AnyObject {
	var handler: (any RequestHandler)? { get set }
	/// What the server is doing now.
	var current: Request? { get }
	/// Those that have not ended.
	var unfinished: [Request] { get }

	func send(_ commands: [Command], for request: Request)
	/// Sends something that is only answered if it fails.
	func send(_ command: Command)
	/// Takes what tells about the progress of requests.
	func receive(_ message: ServerMessage)
	/// Forgets everything after the connection has ended.
	func removeAll()
}

/// The way for Wired 1.1. Each request is sent between two pings, whose replies tell what the server says about it, since it
/// replies in order.
final class PingedRequests: Requests {
	/// What the reply to a ping means.
	private enum Marker {
		case login
		case start(Request)
		case end
		/// The ping itself was the request.
		case ping(Request)
	}

	weak var handler: (any RequestHandler)?
	private(set) var current: Request?

	private var markers = [Marker.login]
	private let link: Link
	/// Whether the server may have transfers in its queue. It also reports their failures, without saying what has failed.
	private let hasQueue: () -> Bool

	init(_ link: Link, hasQueue: @escaping () -> Bool) {
		self.link = link
		self.hasQueue = hasQueue
	}

	var unfinished: [Request] {
		[current].compactMap(\.self) + markers.compactMap { marker in
			switch marker {
			case .start(let request), .ping(let request): request
			case .login, .end: nil
			}
		}
	}

	func send(_ commands: [Command], for request: Request) {
		if commands == [.ping] {
			return mark(.ping(request))
		}

		mark(.start(request))
		commands.forEach { link.send($0) }
		mark(.end)
	}

	func send(_ command: Command) {
		if hasQueue() {
			send([command], for: Request(.command(command)))
		} else {
			link.send(command)
		}
	}

	private func mark(_ marker: Marker) {
		markers.append(marker)
		link.send(.ping)
	}

	func receive(_ message: ServerMessage) {
		switch message {
		case .pong: receivePong()
		case .error(let error): receive(error)
		default: break
		}
	}

	private func receivePong() {
		guard !markers.isEmpty else { return }

		switch markers.removeFirst() {
		case .login:
			break

		case .start(let request):
			current = request

		case .end:
			let ended = current

			current = nil
			ended.map(finish)

		case .ping(let request):
			handler?.finish(request)
		}
	}

	private func finish(_ request: Request) {
		if case .exchange(let exchange) = request.purpose {
			exchange.takeStrayFailures().forEach { handler?.receiveStray($0) }

			if exchange.hasDoubtfulFailure {
				handler?.receiveDoubtfulFailure()
			}
		}

		handler?.finish(request)
	}

	private func receive(_ error: ServerError) {
		guard let current else { return handler?.receiveStray(error) ?? () }

		switch current.purpose {
		case .exchange:
			handler?.receive(error, about: current)
		case .userInfo where error.code == .clientNotFound:
			handler?.receive(error, about: current)
		case .command(let command) where command.answer == .otherErrors:
			handler?.receiveStray(error)
		case .createChat where current.isAnswered:
			handler?.receiveStray(error)
		case .userInfo, .publicUsers, .news, .measurement:
			handler?.receiveStray(error)
		case .createChat, .join, .command:
			handler?.receive(error, about: current)

			if error.code == .commandFailed {
				handler?.receiveDoubtfulFailure()
			}
		}
	}

	func removeAll() {
		markers = []
		current = nil
	}
}

/// The way for Wired 1.2. Each command has a tag, and the server ends it with a message that has the same one.
final class TaggedRequests: Requests {
	weak var handler: (any RequestHandler)?

	private let link: Link
	private let hasTransferTags: Bool
	private var requests: [Tag: Request] = [:]
	/// The tags of these requests in the order of their commands, in which the server carries them out.
	private var order: [Tag] = []
	/// Those of transfers whose end the server will tell.
	private var transferTags: Set<Tag> = []
	private let tags: ClosedRange<Tag>
	private var lastTag: Tag
	/// The most bytes of a command.
	private var commandLength: Int

	init(_ link: Link, agreement: Agreement, tags: ClosedRange<Tag> = 1...999_999_999) {
		self.link = link
		self.tags = tags
		lastTag = tags.upperBound
		hasTransferTags = agreement.capabilities.contains(.transfers)
		commandLength = agreement.parameters.commandLength
	}

	var current: Request? {
		order.first.flatMap { requests[$0] }
	}

	var unfinished: [Request] {
		order.compactMap { requests[$0] }
	}

	func send(_ commands: [Command], for request: Request) {
		// If one of them is not sent, the others must not end the request too early.
		request.openCommandCount += 1

		for command in commands {
			send(command, for: request)
		}

		endCommand(of: request)
	}

	func send(_ command: Command) {
		send([command], for: Request(.command(command)))
	}

	private func send(_ command: Command, for request: Request) {
		let tag = nextTag()

		// The server would close the connection.
		guard command.encoded(with: tag).utf8.count <= commandLength else {
			return handler?.receive(ServerError(code: .contentRefused, text: ""), about: request) ?? ()
		}

		request.openCommandCount += 1
		requests[tag] = request
		order.append(tag)

		if hasTransferTags, command.isTransfer {
			transferTags.insert(tag)

			if case .exchange(let exchange) = request.purpose {
				exchange.transferTag(tag)
			}
		}

		link.send(command, tag: tag)
	}

	/// The next tag that the server doesn't use any more.
	private func nextTag() -> Tag {
		repeat {
			lastTag = lastTag < tags.upperBound ? lastTag + 1 : tags.lowerBound
		} while requests[lastTag] != nil || transferTags.contains(lastTag)

		return lastTag
	}

	func receive(_ message: ServerMessage) {
		switch message {
		case .commandEnded(let tag, let error, let hasMore, let delivery, let created, _, let summary):
			if hasMore || delivery != nil || created != nil || summary != nil, case .exchange(let exchange) = requests[tag]?.purpose {
				exchange.receive(message)
			}

			end(tag, error: error)

		case .transferEnded(let tag, _):
			transferTags.remove(tag)

		case .agreement(let agreement?):
			commandLength = agreement.parameters.commandLength

		// All commands have tags, so this can only be about a transfer, whose end has a tag as well if that was agreed on.
		case .error(let error) where error.code == .commandFailed:
			if !hasTransferTags {
				handler?.receiveQueueFailure()
			}

		case .error(let error):
			handler?.receiveStray(error)

		default:
			break
		}
	}

	private func end(_ tag: Tag, error: ServerError?) {
		guard let request = requests.removeValue(forKey: tag) else { return }

		if let index = order.firstIndex(of: tag) {
			order.remove(at: index)
		}

		if let error {
			transferTags.remove(tag)
			handler?.receive(error, about: request)
		}

		endCommand(of: request)
	}

	private func endCommand(of request: Request) {
		request.openCommandCount -= 1

		if request.openCommandCount == 0 {
			handler?.finish(request)
		}
	}

	func removeAll() {
		requests = [:]
		order = []
		transferTags = []
	}
}

private extension Command {
	/// Whether the server tells later how this has ended.
	var isTransfer: Bool {
		switch self {
		case .get, .put: true
		default: false
		}
	}
}
