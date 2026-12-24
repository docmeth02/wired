import Foundation
import Observation

/// The transfers of a server.
@MainActor @Observable
final class Transfers {
	/// More files are not loaded from a folder.
	private static let maximumFiles = 100_000
	private static let refreshInterval = Duration.milliseconds(330)
	/// Between two files of a folder, the server often lets a transfer wait for a moment only.
	private static let queueDelay = Duration.milliseconds(500)
	private static let maximumUploadAttempts = 4
	/// How many names are tried for a download, "name 2" and so on.
	private static let maximumNames = 1000

	private(set) var transfers: [Transfer] = []

	/// Called with a file that was loaded for a preview, in a folder that has to be removed.
	@ObservationIgnored var showPreview: (URL, PreviewKind) -> Void = { _, _ in }

	@ObservationIgnored private weak var session: Session?
	private let settings: Settings
	private let reservedPaths: ReservedPaths
	private let alerts: AlertQueue

	/// Those who wait for the server to say that a transfer can begin, with its path.
	@ObservationIgnored private var waiting: [String: (transfer: Transfer, tickets: AsyncStream<TransferTicket>.Continuation)] = [:]
	@ObservationIgnored private var refresh: Task<Void, Never>?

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
		add(Transfer(upload: url, to: RemotePath.child(url.lastPathComponent, of: folder)))
	}

	@discardableResult
	private func add(_ transfer: Transfer) -> Bool {
		guard !unfinished.contains(where: { RemotePath.isEqual(transfer.remotePath, orBelow: $0.remotePath) || RemotePath.isEqual($0.remotePath, orBelow: transfer.remotePath) }) else {
			alerts.show(TransferError.alreadyTransferring(transfer.name), of: session?.name)

			return false
		}

		transfers.append(transfer)
		startNext()

		return true
	}

	/// Starts or continues a transfer at once, also if others are running.
	func start(_ transfer: Transfer) {
		guard transfer.canStart else { return }

		guard let session, session.isConnected else { return transfer.change(to: .disconnected) }

		transfer.change(to: .requested)
		transfer.work = Task { [previous = transfer.work] in
			await previous?.value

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

	private func end(_ transfer: Transfer) {
		guard transfer.state != .finished else { return }

		transfer.work?.cancel()
		transfer.change(to: .stopped)
		reservedPaths.release(transfer)

		if transfer.isPreview, let folder = transfer.destination?.deletingLastPathComponent() {
			Task { [work = transfer.work] in
				await work?.value
				Self.removePreview(in: folder)
			}
		}
	}

	static func removePreview(in folder: URL) {
		try? FileManager.default.removeItem(at: folder)
	}

	/// Starts what is waiting for its turn: everything, or one download and one upload at a time.
	private func startNext() {
		guard session?.isConnected == true else { return }

		for transfer in transfers where transfer.state == .queued {
			if !settings.queuesTransfers || !transfers.contains(where: { $0.isActive && $0.direction == transfer.direction }) {
				start(transfer)
			}
		}
	}

	// MARK: - Connection

	func connectionBegan() {
		for transfer in transfers where transfer.state == .disconnected {
			if settings.queuesTransfers, transfers.contains(where: { $0.isActive && $0.direction == transfer.direction }) {
				transfer.change(to: .queued)
			} else {
				start(transfer)
			}
		}

		startNext()
	}

	/// What is moving may still come to its end.
	func connectionEnded() {
		for transfer in transfers where transfer.isActive && transfer.state != .running {
			transfer.work?.cancel()
			transfer.change(to: .disconnected)
		}
	}

	func close() {
		refresh?.cancel()
		transfers.forEach(end)
		transfers = []
	}

	// MARK: - Replies

	func receive(_ ticket: TransferTicket, for path: String) {
		waiting[path]?.tickets.yield(ticket)
	}

	func receiveQueuePosition(_ position: UInt32, for path: String) {
		guard let transfer = waiting[path]?.transfer else { return }

		guard transfer.state == .running else { return transfer.change(to: .queuedByServer(position: position)) }

		Task {
			try? await Task.sleep(for: Self.queueDelay)

			if waiting[path]?.transfer === transfer, transfer.state == .running {
				transfer.change(to: .queuedByServer(position: position))
			}
		}
	}

	// MARK: - Work

	private func run(_ transfer: Transfer) async {
		let connection = session?.connectionCount

		do {
			if transfer.items == nil {
				try await list(transfer)
			}

			while let item = transfer.items?.first {
				switch transfer.direction {
				case .download: try await download(item, of: transfer)
				case .upload: try await upload(item, of: transfer)
				}
			}

			finish(transfer)
		} catch {
			// Whoever has cancelled the transfer has also changed its state.
			guard !Task.isCancelled else { return }

			fail(transfer, with: error, isNewConnection: connection != session?.connectionCount)
		}

		startNext()
	}

	private func finish(_ transfer: Transfer) {
		if transfer.direction == .download, transfer.isFolder {
			// Programs are folders.
			transfer.url?.quarantine()
		}

		reservedPaths.release(transfer)
		transfer.change(to: .finished)

		if let kind = transfer.previewKind, let url = transfer.url {
			showPreview(url, kind)
		}

		if transfer.isPreview || settings.removesFinishedTransfers {
			transfers.removeAll { $0 === transfer }
		}

		if transfer.direction == .upload {
			session?.files.reload(RemotePath.parent(of: transfer.remotePath))
		}
	}

	private func fail(_ transfer: Transfer, with error: any Error, isNewConnection: Bool) {
		let isLost = error is LinkError

		measure(transfer)

		if isLost, session?.isConnected != true {
			transfer.change(to: .disconnected)
		} else if isLost, isNewConnection {
			// The transfer was lost together with the old connection, which has been replaced already.
			transfer.change(to: .disconnected)
			start(transfer)
		} else {
			// The connection of a transfer may be lost just before that of the user.
			transfer.change(to: isLost ? .disconnected : .stopped, failure: error.fullDescription)
			alerts.show(error, of: transfer.name)
		}
	}

	private func list(_ transfer: Transfer) async throws {
		switch transfer.direction {
		case .download:
			if transfer.isFolder {
				try await listDownload(transfer)
			} else {
				// The size and the place are known when the server has told about the file.
				transfer.finishListing([TransferItem(remotePath: transfer.remotePath, url: URL(filePath: "/"), size: transfer.size)])
			}

		case .upload:
			guard let url = transfer.url else { return }

			if transfer.isFolder {
				try await listUpload(transfer, of: url)
			} else {
				let size = try await runInThread { try LocalFile(reading: url).size }

				transfer.finishListing([TransferItem(remotePath: transfer.remotePath, url: url, size: size)])
			}
		}
	}

	private func listDownload(_ transfer: Transfer) async throws {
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
		let plan = try await runInThread { [files] in try DownloadPlan(files, of: transfer.remotePath, into: destination) }

		transfer.finishListing(plan.items, finishedCount: plan.finishedCount, finishedSize: plan.finishedSize,
			skippedCount: plan.skippedCount)
	}

	private func listUpload(_ transfer: Transfer, of url: URL) async throws {
		transfer.startListing()

		let remotePath = transfer.remotePath
		var plan = try await runInThread { try UploadPlan(url, to: remotePath) }
		var existing: Set<String> = []

		try await perform(plan.folders.map { .createFolder(path: $0) }, ignoring: .fileExists)
		try await perform([.listRecursively(path: remotePath)]) { message in
			if case .file(let file) = message, file.kind == .file, existing.count < Self.maximumFiles {
				existing.insert(file.path)
			}
		}

		let finished = plan.remove(existing)

		transfer.finishListing(plan.items, finishedCount: finished.count, finishedSize: finished.reduce(0) { $0 + $1.size })
	}

	private func download(_ item: TransferItem, of transfer: Transfer) async throws {
		let (size, checksum) = try await fileInfo(item.remotePath)
		let (location, offset) = try await place(item, of: transfer, checksum: checksum)

		let ticket = try await ticket(for: transfer, path: item.remotePath, requestedWith: .get(path: item.remotePath, offset: offset))

		// A download can only continue where the file ends, or before.
		guard ticket.offset <= min(offset, size) else { throw TransferError.invalidOffset }

		let connection = try connection()
		// This cuts the file, so it must not happen after the next attempt has begun.
		let file = try await runInThread({ try location.open(at: ticket.offset) }, onCancel: {})

		try Task.checkCancellation()

		transfer.begin(size: size, offset: ticket.offset, progress: connection.progress)
		try await connection.receive(size - ticket.offset, with: ticket, into: file)
		measure(transfer)

		let url = try await runInThread({ try location.complete() }, onCancel: {})

		if !transfer.isFolder {
			transfer.url = url
		}

		transfer.finishItem()
	}

	private func upload(_ item: TransferItem, of transfer: Transfer) async throws {
		let (file, size, checksum) = try await runInThread {
			let file = try LocalFile(reading: item.url)

			return (file, try file.size, try file.checksum())
		}

		// The end of a connection doesn't tell whether everything has arrived, but the answer to another request does:
		// either the file exists, or it goes on where something is missing.
		for _ in 0..<Self.maximumUploadAttempts {
			let ticket: TransferTicket

			do {
				ticket = try await self.ticket(for: transfer, path: item.remotePath,
					requestedWith: .put(path: item.remotePath, size: size, checksum: checksum))
			} catch let error as ServerError where error.code == .fileExists && transfer.hasSentItem {
				return transfer.finishItem()
			}

			guard ticket.offset <= size else { throw TransferError.invalidOffset }

			let connection = try connection()

			try file.seek(to: ticket.offset)
			transfer.begin(size: size, offset: ticket.offset, progress: connection.progress)
			try await connection.send(size - ticket.offset, with: ticket, from: file)
			measure(transfer)
			transfer.hasSentItem = true
		}

		throw LinkError.closedByServer
	}

	private func fileInfo(_ path: String) async throws -> (size: UInt64, checksum: String) {
		var result: (size: UInt64, checksum: String)?

		try await perform([.stat(path: path)]) { message in
			if case .fileInfo(let file, let checksum, _) = message, file.path == path, file.kind == .file {
				result = (file.size, checksum)
			}
		}

		guard let result else { throw ServerError(code: .fileNotFound, text: "") }

		return result
	}

	/// Asks for a transfer, and waits until it can begin. That may take hours if the server has a queue.
	private func ticket(for transfer: Transfer, path: String, requestedWith command: Command) async throws -> TransferTicket {
		let (tickets, continuation) = AsyncStream<TransferTicket>.makeStream(bufferingPolicy: .bufferingNewest(1))

		waiting[path] = (transfer, continuation)
		defer { waiting[path] = nil }

		try await perform([command])

		for await ticket in tickets {
			return ticket
		}

		throw CancellationError()
	}

	private func perform(_ commands: [Command], ignoring ignoredError: ServerError.Code? = nil,
		receive: @escaping (ServerMessage) -> Void = { _ in }) async throws {
		guard let session else { throw CancellationError() }

		try await session.perform(commands, ignoring: ignoredError, receive: receive)
		try Task.checkCancellation()
	}

	private func connection() throws -> TransferConnection {
		guard let session else { throw CancellationError() }

		return TransferConnection(address: ServerAddress(host: session.address.host, port: session.address.port + 1),
			fingerprint: session.security.fingerprint)
	}

	// MARK: - Places

	/// Finds the place of a file that begins or continues. A place that something else has is left alone.
	private func place(_ item: TransferItem, of transfer: Transfer, checksum: String) async throws -> (DownloadLocation, offset: UInt64) {
		if transfer.isFolder {
			let location = try DownloadLocation(item.url.lastPathComponent, in: item.url.deletingLastPathComponent())

			guard let offset = try await runInThread({ try location.offset(checksum: checksum) }) else {
				throw TransferError.checksumMismatch(transfer.name)
			}

			return (location, offset)
		}

		let first = try firstLocation(for: transfer)
		let hasBegun = transfer.url != nil

		for number in 1...Self.maximumNames {
			let location = first.alternative(number)

			guard reservedPaths.reserve(location.url, for: transfer) else { continue }

			if try await runInThread({ location.exists }) { continue }

			if let offset = try await runInThread({ try location.offset(checksum: checksum) }) {
				transfer.url = location.partialURL

				return (location, offset)
			}

			// Another download has left its part here, unless it was this one.
			guard !hasBegun else { throw TransferError.checksumMismatch(transfer.name) }
		}

		throw TransferError.alreadyTransferring(transfer.name)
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
