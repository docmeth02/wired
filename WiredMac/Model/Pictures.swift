import CoreGraphics
import Foundation
import Observation

/// A picture that others or the user have sent, and what is known of it so far.
@MainActor @Observable
final class RemotePicture: Identifiable {
	enum State {
		/// It is loaded when the user asks for it, or as soon as that is possible.
		case waiting
		case loading
		case shown(ShownPicture)
		case failed(PictureError)
	}

	nonisolated let id: EntryID
	fileprivate(set) var state: State {
		didSet {
			// The server only knows them before a rotation that the file asks for.
			if let turned = shown?.file.shownDimensions, turned == PictureDimensions(width: dimensions.height, height: dimensions.width) {
				dimensions = turned
			}
		}
	}

	/// As the picture is seen, as far as that is known.
	private(set) var dimensions: PictureDimensions

	@ObservationIgnored fileprivate(set) var picture: Picture
	/// The stored entry that it belongs to. Without one, it is not kept on the disk.
	@ObservationIgnored fileprivate var entry: EntryID?
	/// Whether the user has asked for it.
	@ObservationIgnored fileprivate var isWanted = false
	/// How many views show it now.
	@ObservationIgnored fileprivate(set) var viewCount = 0

	fileprivate init(_ picture: Picture, entry: EntryID?) {
		id = picture.id
		self.picture = picture
		self.entry = entry
		dimensions = picture.dimensions
		state = picture.problem.map(State.failed) ?? .waiting
	}

	var shown: ShownPicture? {
		if case .shown(let picture) = state { picture } else { nil }
	}

	/// Whether it makes sense to ask the server for it.
	var canBeLoaded: Bool {
		switch state {
		case .waiting: true
		case .failed(let error): error.isTemporary
		case .loading, .shown: false
		}
	}

	fileprivate var isWaiting: Bool {
		if case .waiting = state { true } else { false }
	}
}

/// A picture that was checked and decoded in the size for a chat.
struct ShownPicture: Sendable {
	let file: PictureFile
	let image: CGImage

	var isAnimated: Bool { file.frameCount > 1 }

	fileprivate var cost: Int { file.data.count + image.bytesPerRow * image.height }
}

private extension Picture {
	/// What it needs in the memory at most, with the image for the chat.
	var expectedCost: Int {
		size + 4 * min(dimensions.pixelCount, PictureDecoder.usualSide * PictureDecoder.usualSide)
	}

	/// Why it is not even worth to load it.
	var problem: PictureError? {
		if kind == nil {
			.unknownKind
		} else if size > PictureFile.maximumBytes {
			.tooLarge(PictureFile.maximumBytes)
		} else if !dimensions.isAllowed {
			.tooManyPixels
		} else {
			nil
		}
	}
}

/// Decodes one picture after the other, because a single one can need much memory for a moment.
actor PictureDecoder {
	static let shared = PictureDecoder()
	/// In pixels, for the largest size in a chat on a screen with a high resolution.
	static let usualSide = 720

	func decode(_ data: Data) throws(PictureError) -> ShownPicture {
		try decode(try PictureFile(data))
	}

	/// Decodes an animation that begins with this picture. Anything else is not what the user has seen.
	func decode(_ data: Data, asAnimationOf still: ShownPicture) throws(PictureError) -> ShownPicture {
		let content = try decode(data)

		guard content.isAnimated, content.file.shownDimensions.hasProportions(of: still.file.shownDimensions), content.file.begins(with: still.image, decodedAs: content.image) else { throw .unreadable }

		return content
	}

	/// Changes a picture of the user before it is sent.
	func prepare(_ original: PictureFile, as preparation: PicturePreparation) throws -> ShownPicture {
		try Task.checkCancellation()

		return try decode(try preparation.file(from: original))
	}

	private func decode(_ file: PictureFile) throws(PictureError) -> ShownPicture {
		ShownPicture(file: file, image: try file.image(maximumSide: Self.usualSide))
	}
}

/// The pictures of a server. They are loaded when they can be seen, and when the settings or the user want it.
@MainActor
final class Pictures {
	/// As many as a server sends at once.
	private static let maximumLoadingCount = 4
	/// The bytes that all pictures in the memory have together, also those that can be seen.
	var maximumCost = 100_000_000
	private static let maximumCount = 1000
	private static let maximumAttempts = 3
	private static let retryDelay: UInt32 = 5
	private static let maximumRetryDelay: UInt32 = 60

	/// Called when the user wants to see a picture in a window of its own.
	var show: (Picture, ShownPicture, _ isPrivate: Bool) -> Void = { _, _, _ in }

	private unowned let session: Session
	private let cache: PictureCache?
	private var section: CacheSection?
	private var store: String?
	private var pictures: [EntryID: RemotePicture] = [:]
	/// Those of messages that are older than the data of the server. Their numbers mean something else now.
	private var outdated: [Picture: RemotePicture] = [:]
	/// Those in the memory, the ones that were seen last at the end.
	private var shown: [EntryID] = []
	private var queue: [RemotePicture] = []
	private var work: [EntryID: Task<Void, Never>] = [:]

	init(session: Session, cache: PictureCache?) {
		self.session = session
		self.cache = cache
	}

	// MARK: - Connection

	func connectionBegan() {
		// The numbers can also have changed if there are no pictures any more.
		guard let agreement = session.agreement, agreement.has(.entries) else { return }

		if let store, store != agreement.parameters.store {
			forgetAll()
		}

		// Another account can see other pictures.
		let section = CacheSection(server: session.address, login: session.credentials.login, store: agreement.parameters.store)

		store = agreement.parameters.store
		self.section = section

		if let cache {
			Task { await cache.removeOthers(than: section) }
		}

		// Most of these have failed because the last connection has ended.
		pictures.values.filter(\.canBeLoaded).forEach { $0.state = .waiting }

		update()
	}

	func connectionEnded() {
		work.values.forEach { $0.cancel() }
		(queue + work.keys.compactMap { pictures[$0] }).forEach { $0.state = .waiting }
		(queue, work) = ([], [:])
	}

	/// The numbers mean something else now.
	private func forgetAll() {
		let chats = [session.publicChat] + session.privateChats

		connectionEnded()
		pictures.values.forEach { $0.state = .failed(.gone) }

		for picture in session.messages.conversations.flatMap(\.messages).flatMap(\.pictures) + chats.flatMap(\.transcript.entries).flatMap(\.pictures) where outdated[picture] == nil {
			let gone = pictures[picture.id] ?? RemotePicture(picture, entry: nil)

			gone.state = .failed(.gone)
			outdated[picture] = gone
		}

		(pictures, shown) = ([:], [])
	}

	/// The server has sent these now. After a restore they can be the same as before.
	func received(_ pictures: [Picture]) {
		pictures.forEach { outdated[$0] = nil }
	}

	// MARK: - Seeing

	/// The picture of an entry, or of a message that is not stored.
	func picture(_ picture: Picture, of entry: EntryID?) -> RemotePicture {
		// A view of an old line can still ask for it.
		if let gone = outdated[picture] { return gone }

		if let known = pictures[picture.id] {
			// The same number is always the same file. What was checked before can't become something else.
			(known.picture.name, known.picture.path, known.entry) = (picture.name, picture.path, entry)

			return known
		}

		if pictures.count >= Self.maximumCount {
			pictures = pictures.filter { $0.value.viewCount > 0 || $0.value.shown != nil || work[$0.key] != nil }
		}

		let new = RemotePicture(picture, entry: entry)

		pictures[picture.id] = new

		return new
	}

	/// A view shows this now.
	func appear(_ picture: RemotePicture) {
		picture.viewCount += 1

		if picture.shown != nil {
			touch(picture)
		} else {
			loadIfPossible(picture)
		}
	}

	func disappear(_ picture: RemotePicture) {
		picture.viewCount -= 1

		guard picture.viewCount == 0 else { return }

		if let index = queue.firstIndex(where: { $0 === picture }) {
			queue.remove(at: index)
			picture.state = .waiting
			loadNext()
		}

		// Others may have waited for its place in the memory.
		update()
	}

	/// The user wants to see it, or to try it again.
	func load(_ picture: RemotePicture) {
		picture.isWanted = true

		if picture.canBeLoaded {
			start(picture)
		}
	}

	func open(_ picture: RemotePicture) {
		if let shown = picture.shown {
			show(picture.picture, shown, picture.entry == nil)
		}
	}

	/// Shows a picture before it is sent.
	func open(_ item: PictureDraft.Item) {
		let file = item.original

		show(Picture(id: 0, kind: file.kind, size: file.data.count, name: item.name.printableLine, dimensions: file.dimensions), item.content, false)
	}

	/// Something has changed on which it depends whether pictures are loaded, for example the settings.
	func update() {
		pictures.values.filter { $0.viewCount > 0 }.sorted { $0.id > $1.id }.forEach(loadIfPossible)
	}

	private func loadIfPossible(_ picture: RemotePicture) {
		guard picture.isWaiting, picture.isWanted || session.settings.pictureOptions.loading.includes(picture.picture) && hasSpace(for: picture) else { return }

		start(picture)
	}

	/// Whether this fits into the memory beside all that can be seen or is on its way. Otherwise it waits for a click.
	private func hasSpace(for picture: RemotePicture) -> Bool {
		let used = pictures.values.reduce(0) { sum, other in
			switch other.state {
			case .shown(let shown): sum + (other.viewCount > 0 ? shown.cost : 0)
			case .loading: sum + other.picture.expectedCost
			case .waiting, .failed: sum
			}
		}

		return used + picture.picture.expectedCost <= maximumCost
	}

	// MARK: - Loading

	private func start(_ picture: RemotePicture) {
		// It may have been forgotten because there were many others.
		pictures[picture.id] = picture
		picture.state = .loading
		queue.append(picture)
		loadNext()
	}

	private func loadNext() {
		while work.count < Self.maximumLoadingCount, let picture = queue.first {
			let loadingCost = work.keys.reduce(0) { $0 + (pictures[$1]?.picture.expectedCost ?? 0) }

			guard work.isEmpty || loadingCost + picture.picture.expectedCost <= maximumCost else { return }

			queue.removeFirst()

			// The session has to stay until this has noticed that it was cancelled.
			work[picture.id] = Task { [session] in
				let state = await load(picture, for: session)

				guard !Task.isCancelled else { return }

				work[picture.id] = nil
				picture.state = state
				touch(picture)
				loadNext()
			}
		}
	}

	private func load(_ picture: RemotePicture, for session: Session) async -> RemotePicture.State {
		let place = picture.entry.flatMap { entry in section.map { (entry: entry, section: $0) } }

		if let cache, let place, let data = await cache.data(of: picture.id, in: place.entry, of: place.section),
			let shown = try? await PictureDecoder.shared.decode(data) {
			return .shown(shown)
		}

		guard session.isConnected, session.agreement?.has(.pictures) == true else { return .waiting }

		do {
			let data = try await content(of: picture.picture, for: session)
			let shown = try await PictureDecoder.shared.decode(data)

			if let cache, let place, !Task.isCancelled {
				await cache.save(data, of: picture.id, in: place.entry, of: place.section)
			}

			return .shown(shown)
		} catch {
			return .failed(PictureError(error))
		}
	}

	private func content(of picture: Picture, for session: Session) async throws -> Data {
		var attempt = 1

		while true {
			do {
				var hash: String?

				try await session.perform([.picture(picture.id)]) { message in
					if case .pictureReady(picture.id, let key) = message {
						hash = key
					}
				}

				guard let hash else { throw PictureError.noAnswer }

				return try await session.transferConnection.receive(picture.size, with: TransferTicket(offset: 0, hash: hash))
			} catch let error as ServerError where error.code == .tooManyRequests && attempt < Self.maximumAttempts {
				let delay = max(error.retryDelay ?? Self.retryDelay, 1)

				guard delay <= Self.maximumRetryDelay else { throw error }

				attempt += 1
				try await Task.sleep(for: .seconds(delay))
			}
		}
	}

	/// Keeps a picture that the user has just sent, so that it is not loaded back.
	func add(_ picture: Picture, content: ShownPicture) {
		received([picture])

		let picture = self.picture(picture, of: nil)

		picture.state = .shown(content)
		touch(picture)
	}

	/// Remembers that this was seen last, and gives up others if there are too many.
	private func touch(_ picture: RemotePicture) {
		guard picture.shown != nil else { return }

		shown.removeAll { $0 == picture.id }
		shown.append(picture.id)

		var cost = shown.reduce(0) { $0 + (pictures[$1]?.shown?.cost ?? 0) }

		// Those that can be seen only go for another one that can be seen, and then wait for another click.
		let others = shown.filter { $0 != picture.id }
		let hidden = others.filter { pictures[$0]?.viewCount == 0 }
		let next = picture.viewCount == 0 ? [picture.id] : others.filter { !hidden.contains($0) }

		for id in hidden + next where cost > maximumCost {
			guard let other = pictures[id] else { continue }

			cost -= other.shown?.cost ?? 0
			other.state = .waiting
			other.isWanted = other.isWanted && other.viewCount == 0
			shown.removeAll { $0 == id }
		}
	}

	// MARK: - Changes

	/// An entry has other pictures now, or none because it was deleted.
	func entryChanged(_ entry: EntryID, to newPictures: [Picture] = []) {
		let ids = newPictures.map(\.id)

		forgetPictures(of: entry, except: ids)

		if let cache, let section {
			Task { await cache.remove(entry, of: section, keeping: ids) }
		}
	}

	/// The server has deleted entries together with a board or a topic. If some of them are not known here, nothing at all
	/// stays on the disk.
	func entriesDeleted(_ entries: [EntryID], areAll: Bool) {
		guard !areAll else { return entries.forEach { entryChanged($0) } }

		entries.forEach { forgetPictures(of: $0) }

		if let cache, let section {
			Task { await cache.removeAll(of: section) }
		}
	}

	private func forgetPictures(of entry: EntryID, except ids: [EntryID] = []) {
		for picture in pictures.values where picture.entry == entry && !ids.contains(picture.id) {
			work.removeValue(forKey: picture.id)?.cancel()
			queue.removeAll { $0 === picture }
			shown.removeAll { $0 == picture.id }
			picture.state = .failed(.gone)
			pictures[picture.id] = nil
		}

		loadNext()
	}
}

extension PictureError {
	/// What an error of the server or the connection means for a picture.
	init(_ error: any Error) {
		if let error = error as? PictureError {
			self = error
			return
		}

		switch (error as? ServerError)?.code {
		case .notFound: self = .gone
		case .permissionDenied, .contentRefused: self = .notAllowed
		case .tooManyRequests: self = .busy
		default: self = .failed(error.reasonOrTitle)
		}
	}
}
