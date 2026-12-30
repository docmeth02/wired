import Foundation
import Observation

/// A transfer that waits for the server to say that it can begin.
@MainActor
private final class Waiter {
	enum Reply {
		case ticket(TransferTicket)
		/// The server can't do what it had put into its queue.
		case failure
		/// The server can't do something, which may be this upload.
		case doubt
		/// The server has ended the transfer before it could begin.
		case end(ServerError)
	}

	let transfer: Transfer
	let replies: AsyncStream<Reply>.Continuation
	/// Whether the server has said anything about the transfer since it was asked for it.
	var hasAnswer = false
	/// The number by which the server names the transfer. Otherwise it only tells the path.
	var tag: Tag?
	/// Whether nobody waits for the beginning any longer.
	var isOver = false
	/// The position in the queue of the server.
	var position: UInt32?
	/// Shows the position after a moment.
	var delay: Task<Void, Never>?
	/// Whether the client is asking the server if an upload is still in the queue.
	var isChecking = false
	/// Asks again after a while, until the server says something about the transfer.
	var nextCheck: Task<Void, Never>?

	/// How the server has ended a transfer after its beginning.
	enum End {
		case complete
		case failure(ServerError)
		/// The server hasn't told it, like every one for Wired 1.1.
		case unknown
	}

	private let (ends, end) = AsyncStream<End>.makeStream()

	init(_ transfer: Transfer, replies: AsyncStream<Reply>.Continuation) {
		self.transfer = transfer
		self.replies = replies
	}

	func receiveEnd(_ error: ServerError?) {
		if !isOver, let error {
			replies.yield(.end(error))
		} else {
			end.yield(error.map(End.failure) ?? .complete)
			end.finish()
		}
	}

	/// The connection has ended, so the server will not tell the end.
	func loseEnd() {
		end.finish()
	}

	/// Waits until the server tells how the transfer has ended.
	func end(within limit: Duration) async -> End {
		guard tag != nil else { return .unknown }

		let timer = Task { [end] in
			try await Task.sleep(for: limit)
			end.finish()
		}

		defer { timer.cancel() }

		for await end in ends {
			return end
		}

		return .unknown
	}

	/// The server has said something about the transfer, so it knows it.
	func receiveAnswer(position: UInt32?) {
		hasAnswer = true
		self.position = position
		cancelTasks()
	}

	func check() {
		nextCheck?.cancel()
		isChecking = true
		replies.yield(.doubt)
	}

	func cancelTasks() {
		delay?.cancel()
		nextCheck?.cancel()
	}
}

/// The transfers of a server.
@MainActor @Observable
final class Transfers {
	/// More files are not loaded from a folder.
	private static let maximumFiles = 100_000
	private static let refreshInterval = Duration.milliseconds(330)
	/// Between two files of a folder, the server often lets a transfer wait for a moment only.
	private static let queueDelay = Duration.milliseconds(500)
	/// How often a file is continued that has not come or arrived completely.
	private static let maximumAttempts = 4
	/// More are not of use, as servers have limits for them.
	private static let maximumActive = 10
	/// How long to wait after the server has refused another transfer in its queue.
	private static let retryDelay = Duration.seconds(30)
	/// How long to wait until the server tells that it has an upload completely. Then it is asked for the file.
	private static let confirmationLimit = Duration.seconds(30)
	/// The same if the connection was lost before everything was sent.
	private static let lossLimit = Duration.seconds(5)
	/// How many names are tried for a download, "name 2" and so on.
	private static let maximumNames = 1000

	private(set) var transfers: [Transfer] = [] {
		didSet {
			// A later transfer may get the same ID.
			if selection != nil, selected == nil {
				selection = nil
			}
		}
	}

	var selection: Transfer.ID?

	/// How long an upload is left alone after the server seems to have it still in its queue. Each check costs the server a second.
	@ObservationIgnored var checkDelay = Duration.seconds(300)

	/// How long to wait before a transfer continues whose connection broke, each time that it has not come any further.
	@ObservationIgnored var recoveryDelays: [Duration] = [.seconds(1), .seconds(3), .seconds(10), .seconds(30)]

	/// Called with a file that was loaded for a preview, in a folder that has to be removed.
	@ObservationIgnored var showPreview: (URL, PreviewKind) -> Void = { _, _ in }

	@ObservationIgnored private weak var session: Session?
	private let settings: Settings
	private let reservedPaths: ReservedPaths
	private let alerts: AlertQueue

	/// By the path on the server.
	@ObservationIgnored private var waiting: [String: Waiter] = [:]
	/// Those that have a tag, also after they have begun, until the server tells their end.
	@ObservationIgnored private var tagged: [Tag: Waiter] = [:]
	/// The paths on the server of what is not finished.
	private let remotePaths = ReservedPaths()
	/// Those that were removed, but may still use their files.
	@ObservationIgnored private var ending: [Transfer] = []
	@ObservationIgnored private var refresh: Task<Void, Never>?
	/// Exists while the queue of the server is full.
	@ObservationIgnored private var retry: Task<Void, Never>?

	init(session: Session, settings: Settings, reservedPaths: ReservedPaths, alerts: AlertQueue) {
		self.session = session
		self.settings = settings
		self.reservedPaths = reservedPaths
		self.alerts = alerts
	}

	/// Those that the user still waits for.
	var unfinished: [Transfer] {
		transfers.filter { $0.state != .finished }
	}

	// MARK: - Actions

	/// Loads a file or folder to the folder for downloads.
	func download(_ file: RemoteFile) {
		add(Transfer(download: file))
	}

	/// Loads a file to the place that the Finder has chosen, and returns whether it came.
	func fulfilPromise(of file: RemoteFile, at url: URL) async -> Bool {
		await withCheckedContinuation { continuation in
			let transfer = Transfer(download: file, to: url)

			transfer.completion = { continuation.resume(returning: $0) }

			if !add(transfer) {
				continuation.resume(returning: false)
			}
		}
	}

	func preview(_ file: RemoteFile) {
		guard let kind = PreviewKind(file) else { return }

		// Other files may have the same name.
		let folder = FileManager.default.temporaryDirectory.appending(path: "WiredPreview-\(UUID().uuidString)", directoryHint: .isDirectory)

		guard mkdir(folder.path, 0o700) == 0 else { return alerts.show(TransferError.system(folder)) }

		let transfer = Transfer(download: file, to: folder.appending(path: "-"), previewKind: kind)

		if !add(transfer) {
			Self.removePreview(in: folder)
		}
	}

	func upload(_ url: URL, to folder: String) {
		guard UploadPlan.isUsableName(url.lastPathComponent) else {
			return alerts.show(url.lastPathComponent.hasSuffix(DownloadLocation.partialExtension) ?
				TransferError.partialFile(url.lastPathComponent.printableLine) : .unusableName(url.lastPathComponent.printableLine))
		}

		add(Transfer(upload: url, to: RemotePath.child(url.lastPathComponent, of: folder)))
	}

	@discardableResult
	private func add(_ transfer: Transfer) -> Bool {
		guard remotePaths.reserve(transfer.remotePath, for: transfer) else {
			alerts.show(TransferError.alreadyTransferring(transfer.name), of: session?.name)

			return false
		}

		transfers.append(transfer)

		if canStartNext, hasRoom(for: transfer.direction) {
			start(transfer)
		}

		return true
	}

	/// Starts or continues a transfer at once, also if others are running.
	func start(_ transfer: Transfer) {
		guard transfer.canStart else { return }

		guard let session, session.isConnected else { return transfer.change(to: .disconnected) }

		transfer.change(to: .requested)
		transfer.work = Task { [previous = transfer.work] in
			await previous?.value

			// One that was removed may still write to the same file. If this one was removed itself, it is among them and
			// would wait for its own end.
			for other in ending where !Task.isCancelled {
				await other.work?.value
			}

			if !Task.isCancelled {
				await run(transfer)
			}
		}
		startRefreshing()
	}

	func pause(_ transfer: Transfer) {
		guard transfer.canPause else { return }

		transfer.work?.cancel()
		measure(transfer)
		transfer.change(to: .paused)
		startNext()
	}

	/// Removes a transfer from the list. What has been loaded stays, so that it can be continued later.
	func remove(_ transfer: Transfer) {
		let isActive = transfer.isActive

		end(transfer)
		transfers.removeAll { $0 === transfer }

		if isActive {
			startNext()
		}
	}

	func removeFinished() {
		transfers.removeAll { $0.state == .finished }
	}

	/// Changes the order of the transfers that are not finished, which is that of the queue.
	func move(from source: IndexSet, to destination: Int) {
		var unfinished = unfinished

		unfinished.move(fromOffsets: source, toOffset: destination)
		transfers = unfinished + transfers.filter { $0.state == .finished }
	}

	/// Moves a transfer by one place in the queue.
	func move(_ transfer: Transfer, up: Bool) {
		if let index = unfinished.firstIndex(where: { $0 === transfer }), canMove(transfer, up: up) {
			move(from: [index], to: up ? index - 1 : index + 2)
		}
	}

	func canMove(_ transfer: Transfer, up: Bool) -> Bool {
		let other = up ? unfinished.first : unfinished.last

		return transfer.state != .finished && other !== transfer
	}

	var selected: Transfer? {
		transfers.first { $0.id == selection }
	}

	private func end(_ transfer: Transfer) {
		guard transfer.state != .finished else { return }

		transfer.work?.cancel()
		transfer.change(to: .stopped)
		remotePaths.release(transfer)
		removePreview(of: transfer)

		guard let work = transfer.work else { return reservedPaths.release(transfer) }

		ending.append(transfer)

		Task {
			await work.value
			reservedPaths.release(transfer)
			removePreview(of: transfer)
			ending.removeAll { $0 === transfer }
		}
	}

	private func removePreview(of transfer: Transfer) {
		if transfer.isPreview, let folder = transfer.destination?.deletingLastPathComponent() {
			Self.removePreview(in: folder)
		}
	}

	/// Removes the files of previews that are not shown yet.
	func removePreviews() {
		transfers.filter(\.isPreview).forEach(end)
	}

	static func removePreview(in folder: URL) {
		try? FileManager.default.removeItem(at: folder)
	}

	/// Starts what is waiting for its turn, as far as there is room.
	private func startNext() {
		guard canStartNext else { return }

		var directions: Set<Transfer.Direction> = [.download, .upload]

		for transfer in transfers where transfer.state == .queued && directions.contains(transfer.direction) {
			if hasRoom(for: transfer.direction) {
				start(transfer)
			} else {
				directions.remove(transfer.direction)
			}
		}
	}

	private var canStartNext: Bool {
		session?.isConnected == true && retry == nil
	}

	private func hasRoom(for direction: Transfer.Direction) -> Bool {
		let maximum = settings.queuesTransfers ? 1 : Self.maximumActive
		var count = 0

		// Those that are active are usually among the first of many.
		for transfer in transfers where transfer.isActive && transfer.direction == direction {
			count += 1

			if count == maximum { return false }
		}

		return true
	}

	/// The server takes no more transfers until others have ended, which may also be those of another client.
	private func waitForServer() {
		retry?.cancel()
		retry = Task {
			if (try? await Task.sleep(for: Self.retryDelay)) != nil {
				endWaiting()
			}
		}
	}

	private func endWaiting() {
		retry?.cancel()
		retry = nil
		startNext()
	}

	// MARK: - Connection

	func connectionBegan() {
		for transfer in transfers where transfer.state == .disconnected {
			transfer.change(to: .queued)
		}

		endWaiting()
	}

	/// What is moving may still come to its end.
	func connectionEnded() {
		let waitingTransfers = Set(waiting.values.map(\.transfer.id))

		for transfer in transfers where transfer.isActive && (transfer.state != .running || waitingTransfers.contains(transfer.id)) {
			transfer.work?.cancel()

			if transfer.isPreview {
				remove(transfer)
			} else {
				transfer.change(to: .disconnected)
			}
		}

		// The next connection begins with the same tags.
		tagged.values.forEach { $0.loseEnd() }
		tagged = [:]
	}

	func close() {
		refresh?.cancel()
		retry?.cancel()
		transfers.forEach(end)
		transfers = []
	}

	// MARK: - Replies

	/// Finds out which transfer the server means. Several can have had the same path.
	private func waiter(for path: String, tag: Tag?) -> Waiter? {
		if let tag {
			return tagged[tag].flatMap { $0.isOver ? nil : $0 }
		}

		return waiting[path].flatMap { $0.tag == nil ? $0 : nil }
	}

	func receive(_ ticket: TransferTicket, for path: String, tag: Tag?) {
		guard let waiter = waiter(for: path, tag: tag) else { return }

		waiter.receiveAnswer(position: nil)
		waiter.replies.yield(.ticket(ticket))
	}

	func receiveEnd(of tag: Tag, error: ServerError?) {
		tagged.removeValue(forKey: tag)?.receiveEnd(error)
	}

	func receiveQueuePosition(_ position: UInt32, for path: String, tag: Tag?) {
		guard let waiter = waiter(for: path, tag: tag) else { return }

		let transfer = waiter.transfer

		waiter.receiveAnswer(position: position)

		guard transfer.state == .running else { return transfer.change(to: .queuedByServer(position: position)) }

		waiter.delay = Task {
			if (try? await Task.sleep(for: Self.queueDelay)) != nil, transfer.state == .running {
				measure(transfer)
				transfer.change(to: .queuedByServer(position: position))
			}
		}
	}

	/// Whether the server has been asked for a transfer that has not begun.
	var isWaitingForServer: Bool {
		!waiting.isEmpty
	}

	/// The server could not begin with something in its queue, but it doesn't say with what. That must be the first
	/// one, for which it is asked again. Servers of today only do this with uploads. Returns whether there is one.
	@discardableResult
	func receiveFailure() -> Bool {
		let queued = waiting.values.filter { $0.position != nil }
		let uploads = queued.filter { $0.transfer.direction == .upload }

		guard let waiter = (uploads.isEmpty ? queued : uploads).min(by: { $0.position ?? 0 < $1.position ?? 0 }) else { return false }

		waiter.position = nil
		waiter.cancelTasks()
		waiter.replies.yield(.failure)

		return true
	}

	/// The server could not begin with an upload in its queue, and has removed it. If there is only one, it is asked for that again.
	func receiveQueueFailure() {
		switch waiting.values.count(where: { $0.position != nil && $0.transfer.direction == .upload }) {
		case 0: break
		case 1: receiveFailure()
		default: alerts.show(TransferError.unknownUpload, of: session?.name)
		}
	}

	/// The server could not do something, which was either the last command or the first upload in its queue.
	func receiveDoubtfulFailure() {
		let uploads = waiting.values.filter { $0.position != nil && !$0.isChecking && $0.transfer.direction == .upload }

		uploads.min { $0.position ?? 0 < $1.position ?? 0 }?.check()
	}

	// MARK: - Work

	private func run(_ transfer: Transfer) async {
		while await attempt(transfer) {}
	}

	/// Returns whether the transfer has to go on where its connection broke.
	private func attempt(_ transfer: Transfer) async -> Bool {
		let connection = session?.connectionCount

		do {
			if !transfer.isListed {
				let listing = try await list(transfer)

				// The connection may have ended while the files on this computer were being looked at.
				try Task.checkCancellation()
				transfer.finishListing(listing)
			}

			while let item = transfer.currentItem {
				switch transfer.direction {
				case .download: try await download(item, of: transfer)
				case .upload: try await upload(item, of: transfer)
				}
			}

			// Its last file may have become complete just when the user has removed it.
			guard !ending.contains(where: { $0 === transfer }) else { return false }

			finish(transfer)
		} catch {
			// Whoever has cancelled the transfer has also changed its state.
			guard !Task.isCancelled else { return false }

			if let error = error as? ServerError, error.code == .queueLimitExceeded {
				transfer.change(to: .queued)

				waitForServer()

				return false
			}

			if error is LinkError {
				await checkArrival(of: transfer)

				guard !Task.isCancelled else { return false }

				if session?.isConnected == true, connection == session?.connectionCount, let delay = recoveryDelay(for: transfer, after: error) {
					transfer.change(to: .recovering)
					try? await Task.sleep(for: delay)

					guard !Task.isCancelled else { return false }

					transfer.change(to: .requested)

					return true
				}
			}

			fail(transfer, with: error, isNewConnection: connection != session?.connectionCount)
		}

		endWaiting()

		return false
	}

	/// Finds out how far a transfer has come whose connection was lost.
	///
	/// That may happen just before the connection of the user is lost. The answer of the server, or its absence, tells whether
	/// that is still there.
	private func checkArrival(of transfer: Transfer) async {
		measure(transfer)

		if transfer.direction == .upload, let item = transfer.currentItem {
			if let info = try? await visibleFileInfo(item.remotePath + DownloadLocation.partialExtension) {
				transfer.noteArrival(of: info.size)
			}
		} else {
			transfer.noteArrival()
			try? await perform([.stat(path: "/")])
		}
	}

	/// How long to wait before a transfer goes on after an error, or `nil` if it doesn't.
	private func recoveryDelay(for transfer: Transfer, after error: any Error) -> Duration? {
		switch error as? LinkError {
		// Servers for Wired 1.1 may cut the connection of an upload that they can't store, instead of ending it.
		case .lost where transfer.direction == .download || session?.hasCertainErrors == true: break
		case .notConnected where transfer.lossCount > 0: break
		default: return nil
		}

		return recoveryDelays.indices.contains(transfer.lossCount) ? recoveryDelays[transfer.lossCount] : nil
	}

	private func begin(_ transfer: Transfer, size: UInt64, offset: UInt64, progress: TransferProgress) {
		if !transfer.hasBegun, !transfer.isPreview {
			session?.report(.transferStarted, transfer.name, .transfers)
		}

		transfer.begin(size: size, offset: offset, progress: progress)
	}

	private func finish(_ transfer: Transfer) {
		if transfer.direction == .download, transfer.isFolder {
			// Programs are folders.
			transfer.url?.quarantine()
		}

		reservedPaths.release(transfer)
		remotePaths.release(transfer)
		transfer.change(to: .finished)

		if !transfer.isPreview {
			session?.report(.transferFinished, transfer.name, .transfers)
		}

		if let kind = transfer.previewKind, let url = transfer.url {
			showPreview(url, kind)
		}

		if transfer.isPreview || settings.removesFinishedTransfers && transfer.unconfirmedFileCount == 0 {
			transfers.removeAll { $0 === transfer }
		}

		if transfer.direction == .upload {
			session?.files.reload(RemotePath.parent(of: transfer.remotePath))
		}
	}

	private func fail(_ transfer: Transfer, with error: any Error, isNewConnection: Bool) {
		let isLost = error is LinkError

		measure(transfer)

		if transfer.isPreview {
			remove(transfer)

			if !isLost || session?.isConnected == true {
				alerts.showTransferFailure(error, of: transfer.name)
			}
		} else if isLost, session?.isConnected != true {
			transfer.change(to: .disconnected)
		} else if isLost, isNewConnection {
			// The transfer was lost together with the old connection, which has been replaced already.
			transfer.change(to: .disconnected)
			start(transfer)
		} else {
			// What was lost alone goes on after the next login at the latest.
			transfer.change(to: isLost ? .disconnected : .stopped, failure: error.fullDescription)
			alerts.showTransferFailure(error, of: transfer.name)
		}
	}

	private func list(_ transfer: Transfer) async throws -> TransferListing {
		switch transfer.direction {
		case .download:
			if transfer.isFolder { return try await listDownload(transfer) }

			// The size and the place are known when the server has told about the file.
			return TransferListing(items: [TransferItem(remotePath: transfer.remotePath, url: URL(filePath: "/"), size: transfer.size)])

		case .upload:
			guard let url = transfer.url else { preconditionFailure("An upload has a file from the beginning") }

			if transfer.isFolder { return try await listUpload(transfer, of: url) }

			let size = try await runInThread { try LocalFile(reading: url).size }
			let items = [TransferItem(remotePath: transfer.remotePath, url: url, size: size)]

			try await warnAboutResourceForks(of: items)

			return TransferListing(items: items)
		}
	}

	private func listDownload(_ transfer: Transfer) async throws -> TransferListing {
		var files: [RemoteFile] = []

		transfer.startListing()

		try await perform([.listRecursively(path: transfer.remotePath)]) { message in
			if case .file(let file) = message, files.count <= Self.maximumFiles {
				files.append(file)

				if file.kind == .file {
					transfer.countListedFile()
				}
			}
		}

		guard files.count <= Self.maximumFiles else { throw TransferError.tooManyFiles }

		let destination = try folder(for: transfer)
		let plan = try await runInThread { [files, remotePath = transfer.remotePath] cancellation in
			try DownloadPlan(files, of: remotePath, into: destination, cancellation: cancellation)
		}

		return TransferListing(items: plan.items, finishedCount: plan.finishedCount, finishedSize: plan.finishedSize,
			skippedCount: plan.skippedCount)
	}

	private func listUpload(_ transfer: Transfer, of url: URL) async throws -> TransferListing {
		transfer.startListing()

		let remotePath = transfer.remotePath
		var plan = try await runInThread { try UploadPlan(url, to: remotePath, cancellation: $0) }
		var existing: Set<String> = []

		try await perform(plan.folders.map { .createFolder(path: $0) }, ignoring: .fileExists)
		try await perform([.listRecursively(path: remotePath)]) { message in
			if case .file(let file) = message, file.kind == .file, existing.count < Self.maximumFiles {
				existing.insert(file.path)
			}
		}

		let finished = plan.remove(existing)

		try await warnAboutResourceForks(of: plan.items)

		return TransferListing(items: plan.items, finishedCount: finished.count, finishedSize: finished.reduce(0) { $0 &+ $1.size },
			skippedCount: plan.skippedCount)
	}

	private func warnAboutResourceForks(of items: [TransferItem]) async throws {
		guard settings.checksResourceForks else { return }

		let files = try await runInThread { items.withResourceFork }

		try Task.checkCancellation()

		guard let first = files.first else { return }

		alerts.showResourceForks(files.count, name: first.url.lastPathComponent.printableLine)
	}

	private func download(_ item: TransferItem, of transfer: Transfer) async throws {
		// The file on the server may grow between the two requests. Then the rest is still missing.
		for _ in 0..<Self.maximumAttempts {
			let info = try await fileInfo(item.remotePath)

			if let kind = transfer.previewKind, info.size > kind.maximumSize { throw TransferError.tooLarge(transfer.name) }

			let (location, offset) = try await place(item, of: transfer, info: info)
			let (ticket, _) = try await ticket(for: transfer, path: item.remotePath, requestedWith: .get(path: item.remotePath, offset: offset))

			// A download can only continue where the file ends, or before.
			guard ticket.offset <= min(offset, info.size) else { throw TransferError.invalidOffset }

			let connection = try connection()
			// This cuts the file, so it must not happen after the next attempt has begun.
			let file = try await runInThread({ try location.open(at: ticket.offset) }, onCancel: {})

			try Task.checkCancellation()

			begin(transfer, size: info.size, offset: ticket.offset, progress: connection.progress)

			let end = try await connection.receive(info.size - ticket.offset, with: ticket, into: file)

			measure(transfer)

			let isComplete = switch end {
			case .clean: true
			case .more: false
			// Everything has arrived that was there at first. If the file is gone now, there can't be more of it.
			case .unknown: try await visibleFileInfo(item.remotePath).map { $0.size == info.size } ?? true
			}

			if isComplete {
				let url = try await runInThread({ try location.complete() }, onCancel: {})

				if !transfer.isFolder {
					transfer.url = url
				}

				return transfer.finishItem()
			}
		}

		throw TransferError.fileChanged(RemotePath.name(of: item.remotePath).printableLine)
	}

	private func upload(_ item: TransferItem, of transfer: Transfer) async throws {
		let (file, version) = try await runInThread {
			let file = try LocalFile(reading: item.url)

			return (file, try file.version())
		}
		let info = version.info

		var failure: ServerError?
		var end = LinkError.closedByServer

		for _ in 0..<Self.maximumAttempts {
			var arrival = Arrival.partial

			// The end of the connection doesn't tell whether everything has arrived.
			if transfer.hasSentItem {
				arrival = try await self.arrival(of: item.remotePath, info: transfer.sentVersion?.info ?? info)

				switch arrival {
				case .complete:
					return transfer.finishItem()
				case .nothing where transfer.sentConnectionCount == session?.connectionCount:
					// The next attempt sends it again, unless the server has received it late.
					transfer.sentConnectionCount = nil

					throw end
				case .gone:
					return transfer.finishItem(isConfirmed: false)
				case .partial, .nothing, .hidden:
					break
				}
			}

			let isOutdated = transfer.sentVersion.map { $0 != version } ?? false

			// The queue of the server may be long, so this is better known before.
			if isOutdated, let part = try await visibleFileInfo(item.remotePath + DownloadLocation.partialExtension), part.size > 0 {
				throw outdated(item, of: transfer)
			}

			let ticket: TransferTicket
			let waiter: Waiter

			do {
				(ticket, waiter) = try await self.ticket(for: transfer, path: item.remotePath,
					requestedWith: .put(path: item.remotePath, size: info.size, checksum: info.checksum))
			} catch let error as ServerError where error.code == .fileExists && transfer.hasSentItem {
				if arrival == .hidden {
					return transfer.finishItem(isConfirmed: false)
				}

				continue
			} catch let error as ServerError where error.code == .checksumMismatch && isOutdated {
				throw outdated(item, of: transfer)
			}

			// What was still on its way got lost with the old connection.
			if arrival != .partial, transfer.sentConnectionCount != session?.connectionCount {
				transfer.hasSentItem = false
			}

			// The file may also have changed while the upload was in the queue.
			if ticket.offset > 0 {
				let currentVersion = try await runInThread { try file.version() }

				if isOutdated || currentVersion != version {
					try? await self.connection().giveBack(ticket)

					throw outdated(item, of: transfer)
				}
			}

			guard ticket.offset <= info.size else { throw TransferError.invalidOffset }

			// Never send all of it twice. Without a failure, somebody has already taken the file away.
			if transfer.hasSentItem || failure != nil, ticket.offset == 0, info.size > 0 {
				try? await self.connection().giveBack(ticket)

				if let failure { throw failure }

				return transfer.finishItem(isConfirmed: false)
			}

			let connection = try connection()

			try file.seek(to: ticket.offset)
			begin(transfer, size: info.size, offset: ticket.offset, progress: connection.progress)
			// Now it is certain that not all of it had arrived.
			transfer.hasSentItem = false
			transfer.sentVersion = version
			transfer.sentConnectionCount = session?.connectionCount

			do {
				end = try await connection.send(info.size - ticket.offset, with: ticket, from: file)
				transfer.hasSentItem = true
			} catch let error as LinkError {
				switch error {
				case .lost, .closedByServer: end = error
				default: throw error
				}
			}

			let isSent = transfer.hasSentItem

			measure(transfer)

			switch await waiter.end(within: isSent ? Self.confirmationLimit : Self.lossLimit) {
			case .complete:
				return transfer.finishItem()

			case .failure(let error):
				transfer.hasSentItem = false
				failure = error

				switch error.code {
				// The server doesn't tell the reason, but this is one.
				case .commandFailed where end != .closedByServer || !isSent: throw end
				// A part may be missing.
				case .commandFailed: break
				case .fileExists: throw TransferError.nameTaken(RemotePath.name(of: item.remotePath).printableLine)
				default: throw error
				}

			case .unknown where !isSent:
				throw end

			case .unknown:
				break
			}
		}

		throw failure ?? end
	}

	/// Stops an upload whose file was changed. If its part on the server is deleted then, all of it can be sent.
	private func outdated(_ item: TransferItem, of transfer: Transfer) -> TransferError {
		transfer.hasSentItem = false

		return .uploadOutdated(RemotePath.name(of: item.remotePath).printableLine)
	}

	/// What has become of a file after all of it was sent.
	private enum Arrival {
		case complete, partial, nothing
		/// The server has neither the file nor a part of it, so it was already moved or deleted there.
		case gone
		/// The user may not look into the folder.
		case hidden
	}

	private func arrival(of path: String, info: FileInfo) async throws -> Arrival {
		if let remoteInfo = try await visibleFileInfo(path) {
			guard remoteInfo == info else { throw TransferError.nameTaken(RemotePath.name(of: path).printableLine) }

			return .complete
		}

		if let partialInfo = try await visibleFileInfo(path + DownloadLocation.partialExtension) {
			return partialInfo.size > 0 ? .partial : info.size > 0 ? .nothing : .partial
		}

		return session?.privileges.viewDropBoxes == true ? .gone : .hidden
	}

	/// `nil` for a file that is not there or that the user may not see.
	private func visibleFileInfo(_ path: String) async throws -> FileInfo? {
		do {
			return try await fileInfo(path)
		} catch let error as ServerError where error.code == .fileNotFound || error.code == .permissionDenied {
			return nil
		}
	}

	private func fileInfo(_ path: String) async throws -> FileInfo {
		var result: FileInfo?

		try await perform([.stat(path: path)]) { message in
			if case .fileInfo(let file, let checksum, _) = message, file.path == path, file.kind == .file {
				result = FileInfo(size: file.size, checksum: checksum)
			}
		}

		guard let result else { throw ServerError(code: .fileNotFound, text: "") }

		return result
	}

	/// Asks for a transfer, and waits until it can begin. That may take hours if the server has a queue.
	private func ticket(for transfer: Transfer, path: String, requestedWith command: Command) async throws -> (TransferTicket, Waiter) {
		let (replies, continuation) = AsyncStream<Waiter.Reply>.makeStream(bufferingPolicy: .bufferingNewest(1))
		let waiter = Waiter(transfer, replies: continuation)

		waiting[path] = waiter
		defer {
			waiter.cancelTasks()
			waiter.isOver = true

			// The next transfer may already wait for the same file.
			if waiting[path] === waiter {
				waiting[path] = nil
			}
		}

		try await request(command, for: waiter)

		var hasFailed = false

		for await reply in replies {
			switch reply {
			case .ticket(let ticket):
				try Task.checkCancellation()

				return (ticket, waiter)

			// The answer to another request has the reason, if it is still not possible.
			case .end(let error) where error.code == .commandFailed && !hasFailed:
				hasFailed = true
				try await request(command, for: waiter)

			case .end(let error): throw error
			case .failure: try await request(command, for: waiter)
			case .doubt: try await check(waiter, requestedWith: command, path: path)
			}
		}

		throw CancellationError()
	}

	private func request(_ command: Command, for waiter: Waiter) async throws {
		waiter.hasAnswer = false

		do {
			try await perform([command], transferTag: { [weak self] tag in
				waiter.tag = tag
				self?.tagged[tag] = waiter
			})
		} catch let error as ServerError where error.code == .commandFailed && waiter.hasAnswer && session?.hasCertainErrors == false {
			// The server has accepted this one, so it means another.
			receiveFailure()
		} catch {
			// The server tells no end of what it has refused.
			waiter.tag.map { tagged[$0] = nil }
			throw error
		}
	}

	/// Asks for an upload again that may still be in the queue of the server. If it is, the server refuses the second
	/// request and the first one keeps its place.
	private func check(_ waiter: Waiter, requestedWith command: Command, path: String) async throws {
		waiter.hasAnswer = false
		defer { waiter.isChecking = false }

		do {
			try await perform([command])
		} catch let error as ServerError where error.code == .commandFailed {
			guard !waiter.hasAnswer else { return }

			// While it waits, the server has an empty file for it.
			if try await visibleFileInfo(path + DownloadLocation.partialExtension) == nil, session?.privileges.viewDropBoxes == true,
				!waiter.hasAnswer {
				throw error
			}
		}

		guard !waiter.hasAnswer else { return }

		waiter.nextCheck = Task { [checkDelay] in
			if (try? await Task.sleep(for: checkDelay)) != nil {
				waiter.check()
			}
		}
	}

	private func perform(_ commands: [Command], ignoring ignoredError: ServerError.Code? = nil,
		receive: @escaping (ServerMessage) -> Void = { _ in }, transferTag: @escaping (Tag) -> Void = { _ in }) async throws {
		guard let session else { throw CancellationError() }

		try await session.perform(commands, ignoring: ignoredError, receive: receive, transferTag: transferTag)
		try Task.checkCancellation()
	}

	private func connection() throws -> TransferConnection {
		guard let session else { throw CancellationError() }

		return session.transferConnection
	}

	// MARK: - Places

	/// Finds the place of a file that begins or continues. A place that something else has is left alone.
	private func place(_ item: TransferItem, of transfer: Transfer, info: FileInfo) async throws -> (DownloadLocation, offset: UInt64) {
		if transfer.isFolder {
			let location = try DownloadLocation(item.url.lastPathComponent, in: item.url.deletingLastPathComponent())

			return (location, try await offset(at: location, info: info))
		}

		// Another file may have got the name meanwhile, so the name is not looked for again.
		if let location = transfer.location {
			return (location, try await offset(at: location, info: info))
		}

		let first = try firstLocation(for: transfer)

		for number in 1...Self.maximumNames {
			let location = first.alternative(number)

			guard reservedPaths.reserve(location.url, for: transfer) else { continue }

			if try await runInThread({ location.exists }) { continue }

			// Otherwise another download has left its part here.
			if let offset = try await runInThread({ try location.offset(size: info.size, checksum: info.checksum) }) {
				transfer.location = location
				transfer.url = location.partialURL

				return (location, offset)
			}
		}

		throw TransferError.alreadyTransferring(transfer.name)
	}

	/// Where a download goes on that has begun before.
	private func offset(at location: DownloadLocation, info: FileInfo) async throws -> UInt64 {
		guard let offset = try await runInThread({ try location.offset(size: info.size, checksum: info.checksum) }) else {
			throw TransferError.checksumMismatch(location.url.lastPathComponent)
		}

		return offset
	}

	/// Finds or creates the folder for a folder. One that is already there is continued.
	private func folder(for transfer: Transfer) throws -> URL {
		if let url = transfer.url, url.kind == .folder { return url }

		let first = try firstLocation(for: transfer)

		for number in 1...Self.maximumNames {
			let url = first.alternative(number).url

			guard url.kind == nil || url.kind == .folder, reservedPaths.reserve(url, for: transfer) else { continue }
			guard url.kind == .folder || mkdir(url.path, 0o777) == 0 else { throw TransferError.system(url) }

			transfer.url = url

			return url
		}

		throw TransferError.alreadyTransferring(transfer.name)
	}

	private func firstLocation(for transfer: Transfer) throws -> DownloadLocation {
		let folder = transfer.destination?.deletingLastPathComponent() ?? settings.downloadFolder
		let name = transfer.isPreview ? nil : transfer.destination?.lastPathComponent

		return try DownloadLocation(name ?? RemotePath.name(of: transfer.remotePath), in: folder.resolvingLinks())
	}

	// MARK: - Progress

	private func startRefreshing() {
		guard refresh == nil else { return }

		refresh = Task { [weak self] in
			while (try? await Task.sleep(for: Self.refreshInterval)) != nil, let self, transfers.contains(where: \.isActive) {
				transfers.forEach(measure)
			}

			self?.refresh = nil
		}
	}

	private func measure(_ transfer: Transfer) {
		let bytes = transfer.measure()

		if bytes > 0 {
			settings.statistics.add(bytes, speed: transfer.speed, to: transfer.direction)
		}
	}
}
