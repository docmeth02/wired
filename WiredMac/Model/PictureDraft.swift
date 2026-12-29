import CoreGraphics
import Foundation
import Observation

/// The pictures that the user has chosen for the next message. They stay until the server has taken them.
@MainActor @Observable
final class PictureDraft {
	@MainActor
	final class Item: Identifiable {
		nonisolated let id: UUID
		let name: String
		/// The original, decoded for the preview.
		let content: ShownPicture
		/// Where the animation comes from that has replaced a still picture.
		let animationHost: String?
		/// Whether there should be an original of the still picture, but none was found that looks like it.
		let lacksAnimation: Bool
		/// What the server has, and since which connection. If only the message fails, it can be used for the next one.
		fileprivate var sent: (picture: Picture, preparation: PicturePreparation, connection: Int, time: ContinuousClock.Instant)?

		var original: PictureFile { content.file }

		fileprivate init(_ source: UnreadSource, content: ShownPicture, animationHost: String? = nil, lacksAnimation: Bool = false) {
			id = source.id
			name = source.name
			self.content = content
			self.animationHost = animationHost
			self.lacksAnimation = lacksAnimation
		}
	}

	/// Where a picture comes from.
	enum Source: Sendable {
		case file(URL)
		case data(Data, name: String)
		/// A still picture of what may be an animation. The first of the originals that looks like it is taken.
		case still(Data, name: String, originals: [Original])

		var name: String {
			switch self {
			case .file(let url): url.lastPathComponent
			case .data(_, let name), .still(_, let name, _): name
			}
		}

		fileprivate func file() throws -> PictureFile {
			switch self {
			case .file(let url): try PictureFile(contentsOf: url)
			case .data(let data, _), .still(let data, _, _): try PictureFile(converting: data)
			}
		}
	}

	/// Where the original of a still picture may be.
	enum Original: Sendable {
		/// The page of a browser, which has everything that belongs to it.
		case archive(Data)
		case link(PictureLink)
	}

	/// What becomes an `Item` with the same identity as soon as it is read.
	struct UnreadSource: Identifiable {
		let id = UUID()
		fileprivate let source: Source

		var name: String { source.name }
	}

	/// The user has sent the message before it was known that there is only the still picture.
	struct AnimationNotSent: LocalizedError {
		var errorDescription: String? { String(localized: "The animation was not sent.") }
		var failureReason: String? { String(localized: "The message has only the still picture, because no animation could be loaded that looks like it.") }
	}

	/// What the server may not find besides the pictures.
	enum Reference {
		case none
		/// Where the message belongs to, such as a topic.
		case place
		case answered
	}

	enum Outcome {
		case sent, failed
		/// The message answers something that doesn't exist any more. It can be sent without that.
		case answeredIsGone
	}

	/// The server has taken the pictures, but not the message.
	private struct MessageFailure: Error {
		let error: any Error

		var isNotFound: Bool { (error as? ServerError)?.code == .notFound }
	}

	private(set) var items: [Item] = []
	/// What is still being read, one after the other.
	private(set) var sources: [UnreadSource] = []
	/// Whether the pictures keep their size and format.
	var keepsOriginals = false
	private(set) var isSending = false
	/// How much of all pictures was sent, from 0 to 1.
	private(set) var progress = 0.0
	/// Why something could not be read or sent.
	private(set) var problem: String?

	/// After this time, the server may have forgotten pictures that no message has used, which happens after ten minutes.
	@ObservationIgnored var uploadLifetime = Duration.seconds(9 * 60)
	/// How the originals of still pictures are loaded.
	@ObservationIgnored var linkConfiguration = PictureLink.configuration
	@ObservationIgnored private var maximumLinkedBytes = PictureFile.maximumBytes
	@ObservationIgnored private var work: Task<Void, any Error>?
	@ObservationIgnored private var reading: Task<Void, Never>?

	/// How many files are being read.
	var readingCount: Int { sources.count }

	/// Whether the next message has pictures, also if they are still being read.
	var hasPictures: Bool { !items.isEmpty || readingCount > 0 }

	/// Whether there is nothing to show.
	var isEmpty: Bool { items.isEmpty && readingCount == 0 && problem == nil }

	/// Whether the pictures would be other ones if they are not kept as they are.
	func hasChanges(maximumBytes: Int) -> Bool {
		items.contains { PicturePreparation(maximumBytes: maximumBytes).changes($0.original) }
	}

	/// The chosen pictures as they were, for what can't be sent any more.
	var originals: [PictureFile] { items.map(\.original) }

	// MARK: - Choosing

	/// Reads the pictures, of which a message can only have a number. Of a still picture, no original with more than `maximumBytes` is taken.
	func add(_ sources: [Source], maximumCount: Int, maximumBytes: Int) {
		guard !isSending else { return }

		(problem, maximumLinkedBytes) = (nil, maximumBytes)

		let free = max(maximumCount - items.count - readingCount, 0)

		if sources.count > free {
			problem = String(localized: "A message can have at most \(maximumCount) pictures.")
		}

		self.sources += sources.prefix(free).map(UnreadSource.init)

		if reading == nil, !self.sources.isEmpty {
			reading = Task { await read() }
		}
	}

	private func read() async {
		while let source = sources.first {
			let result: Result<Item, any Error>

			do {
				result = .success(try await item(from: source))
			} catch {
				result = .failure(error)
			}

			// Everything was removed meanwhile.
			guard !Task.isCancelled else { return }

			switch result {
			case .success(let item): items.append(item)
			case .failure(let error): problem = "\(source.name.printableLine): \(PictureError(error).localizedDescription)"
			}

			sources.removeFirst()
		}

		reading = nil
	}

	private func item(from unread: UnreadSource) async throws -> Item {
		let source = unread.source
		let file = try await runInThread { try source.file() }
		let content = try await PictureDecoder.shared.decode(file.data)

		guard case .still(_, _, let originals) = source else { return Item(unread, content: content) }

		var lacksAnimation = false

		// Whatever is wrong with them, there still is the picture.
		for original in originals {
			let found: (data: Data, host: String?)?

			switch original {
			case .archive(let archive):
				found = try? await runInThread { WebArchive.animation(in: archive).map { ($0.file.data, $0.host) } }

				// Pages have pictures of all kinds.
				guard found != nil else { continue }
			case .link(let link):
				found = try? await link.content(maximumBytes: maximumLinkedBytes, with: linkConfiguration)
			}

			if let found, found.data.count <= maximumLinkedBytes, let animation = try? await PictureDecoder.shared.decode(found.data, asAnimationOf: content) {
				return Item(unread, content: animation, animationHost: found.host)
			}

			lacksAnimation = true
		}

		try Task.checkCancellation()

		return Item(unread, content: content, lacksAnimation: lacksAnimation)
	}

	/// Takes back a picture, also one that is still being read, which can take some time if it comes from the web.
	func remove(_ id: Item.ID) {
		guard !isSending else { return }

		if let index = sources.firstIndex(where: { $0.id == id }) {
			sources.remove(at: index)

			if index == 0 {
				reading?.cancel()
				reading = sources.isEmpty ? nil : Task { await read() }
			}
		} else if let index = items.firstIndex(where: { $0.id == id }) {
			items.remove(at: index)
			problem = nil
		}
	}

	func removeAll() {
		cancel()
		reading?.cancel()
		(items, sources, reading, problem) = ([], [], nil, nil)
	}

	// MARK: - Sending

	/// Sends the pictures and then the message that `message` makes with them. If something fails, they stay with the reason.
	/// `reference` is what the message needs besides them.
	func send(with session: Session, needing reference: Reference = .none, message: @escaping ([Picture]) async throws -> Void) async -> Outcome {
		guard !isSending, hasPictures else { return .failed }

		guard session.canSendPictures else {
			problem = PictureError.notAllowed.localizedDescription

			return .failed
		}

		// One of them could not be read, which the user may not have seen while the others still are.
		guard problem == nil || readingCount == 0 else { return .failed }

		(isSending, progress, problem) = (true, 0, nil)

		func finish() async throws {
			let pictures = try await upload(with: session)

			try Task.checkCancellation()
			// It is too late to cancel this, because the server may have the message already.
			try await Task {
				do {
					try await message(pictures)
				} catch {
					throw MessageFailure(error: error)
				}
			}.value
		}

		let seen = Set(items.map(\.id))
		let work = Task {
			// The files are read to their end if this is cancelled, because the pictures stay.
			try await reading?.waitUntilCancelled()

			// It says which one could not be read, and nothing is sent without it.
			guard problem == nil else { throw CancellationError() }

			let start = ContinuousClock.now

			do {
				try await finish()
			} catch let failure as MessageFailure where failure.isNotFound && mayBeForgotten(since: start, reference) {
				items.forEach { $0.sent = nil }
				try await finish()
			}
		}

		self.work = work

		defer { isSending = false }

		do {
			try await work.value

			if items.contains(where: { $0.lacksAnimation && !seen.contains($0.id) }) {
				session.show(AnimationNotSent())
			}

			(items, keepsOriginals) = ([], false)

			return .sent
		} catch let failure as MessageFailure where failure.isNotFound && reference == .answered {
			problem = Chat.AnsweredIsGone().explanation

			return .answeredIsGone
		} catch let failure as MessageFailure {
			// Both have the same error if the right to send pictures was taken away meanwhile.
			problem = session.isConnected && !session.canSendPictures ? PictureError.notAllowed.localizedDescription : failure.error.reasonOrTitle

			return .failed
		} catch {
			if !(error is CancellationError) {
				problem = PictureError(error).localizedDescription
			}

			return .failed
		}
	}

	/// Whether the server may have deleted pictures, because it only keeps them for some minutes until a message needs them. If the
	/// message needs nothing else, all from before the last attempt can be gone.
	private func mayBeForgotten(since start: ContinuousClock.Instant, _ reference: Reference) -> Bool {
		items.compactMap(\.sent).contains { reference == .none && $0.time < start || .now - $0.time >= uploadLifetime }
	}

	/// Stops sending. The pictures stay.
	func cancel() {
		work?.cancel()
	}

	private func upload(with session: Session) async throws -> [Picture] {
		let preparation = PicturePreparation(keepsOriginal: keepsOriginals, removesDetails: session.settings.pictureOptions.removesDetails,
			maximumBytes: session.maximumPictureBytes)
		var pictures: [Picture] = []

		for (index, item) in items.enumerated() {
			func update(_ share: Double) {
				progress = (Double(index) + share) / Double(items.count)
			}

			if let sent = item.sent, sent.preparation == preparation, sent.connection == session.connectionCount {
				pictures.append(sent.picture)
				update(1)
				continue
			}

			let original = item.original
			let connection = session.connectionCount
			let preparing = Task { try await PictureDecoder.shared.prepare(original, as: preparation) }

			defer { preparing.cancel() }

			try await preparing.waitUntilCancelled()

			let content = try await preparing.value
			var observation: Task<Void, Never>?

			defer { observation?.cancel() }

			let picture = try await session.pictureUploads.send(content.file, name: preparation.name(for: item.name)) { count in
				observation = Task {
					while (try? await Task.sleep(for: .milliseconds(100))) != nil {
						update(min(Double(count.value) / Double(content.file.data.count), 1))
					}
				}
			}

			// The message can come back before it is known that it was sent.
			session.pictures.add(picture, content: content)
			item.sent = (picture, preparation, connection, .now)
			pictures.append(picture)
			update(1)
		}

		return pictures
	}
}

extension PictureDraft: Equatable {
	nonisolated static func == (left: PictureDraft, right: PictureDraft) -> Bool {
		left === right
	}
}
