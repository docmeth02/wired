import Foundation
import Observation

/// A file or folder that is sent to a server or loaded from it.
@MainActor @Observable
final class Transfer: Identifiable {
	enum Direction {
		case download, upload
	}

	enum State: Equatable {
		/// Waits for other transfers of this client.
		case queued
		/// The files of the folder are being collected.
		case listing
		/// The server has not answered yet.
		case requested
		case queuedByServer(position: UInt32)
		case running
		/// Only its connection broke. It continues by itself after a moment.
		case recovering
		case paused
		/// Ended by an error.
		case stopped
		/// Continues when the user is connected again.
		case disconnected
		case finished
	}

	/// How the speed is measured.
	private static let speedInterval: TimeInterval = 10

	let direction: Direction
	/// The file or folder on the server.
	let remotePath: String
	let isFolder: Bool
	/// How the file is shown afterwards, if it is only loaded for that.
	let previewKind: PreviewKind?
	/// Where the user wants a download to be, instead of the folder for downloads.
	let destination: URL?

	/// The file or folder on this computer. A download gets it when it begins.
	var url: URL?
	private(set) var state = State.queued
	/// What went wrong.
	private(set) var failure: String?

	/// The files, or `nil` if a folder has not been listed yet.
	private var items: [TransferItem]?
	private var itemIndex = 0
	private(set) var fileCount = 0
	private(set) var finishedFileCount = 0
	private(set) var skippedFileCount = 0
	/// The files that were sent, but the server could not say whether they have arrived.
	private(set) var unconfirmedFileCount = 0
	private(set) var size: UInt64 = 0
	private(set) var transferred: UInt64 = 0
	/// Bytes per second.
	private(set) var speed = 0.0
	/// The time while content was moving, and how much it was.
	private(set) var duration: TimeInterval = 0
	private(set) var movedBytes: UInt64 = 0

	/// Where a download of a single file writes. It continues there and nowhere else.
	@ObservationIgnored var location: DownloadLocation?

	/// Called once when it has finished or will not continue by itself.
	@ObservationIgnored var completion: ((Bool) -> Void)?

	/// Whether anything has moved since the user has added this.
	@ObservationIgnored private(set) var hasBegun = false

	/// Whether the current file was sent to its end once, but perhaps has not arrived.
	@ObservationIgnored var hasSentItem = false

	/// The current file as it was when the server got the first part of it.
	@ObservationIgnored var sentVersion: LocalFile.Version?

	/// The count of the connection during which the current file was sent last, or `nil` if that was in vain.
	@ObservationIgnored var sentConnectionCount: Int?

	/// How often its connection broke since it has come any further.
	@ObservationIgnored private(set) var lossCount = 0

	/// Does the transfer. A new one has to wait for the last one, which may still write to the file.
	@ObservationIgnored var work: Task<Void, Never>?

	/// What was transferred when the current file began, with the part that was already there.
	@ObservationIgnored private var start: UInt64 = 0
	/// How far it has come for certain.
	@ObservationIgnored private var arrived: UInt64 = 0
	@ObservationIgnored private var progress: TransferProgress?
	@ObservationIgnored private var samples: [(date: Date, bytes: UInt64)] = []
	@ObservationIgnored private var finishedSize: UInt64 = 0
	/// The size of the current file, as far as it is known.
	@ObservationIgnored private var itemSize: UInt64 = 0

	init(download file: RemoteFile, to destination: URL? = nil, previewKind: PreviewKind? = nil) {
		direction = .download
		remotePath = file.path
		isFolder = file.isFolder
		size = file.isFolder ? 0 : file.size
		self.destination = destination
		self.previewKind = previewKind
	}

	init(upload url: URL, to remotePath: String) {
		direction = .upload
		self.remotePath = remotePath
		self.url = url
		isFolder = url.resolvingSymlinksInPath().kind == .folder
		destination = nil
		previewKind = nil
	}

	var name: String {
		RemotePath.name(of: remotePath).printableLine
	}

	var isPreview: Bool { previewKind != nil }

	var isListed: Bool { items != nil }

	/// The file that is next, or `nil` after the last one.
	var currentItem: TransferItem? {
		items.flatMap { $0.indices.contains(itemIndex) ? $0[itemIndex] : nil }
	}

	/// Whether it takes the place of others that wait in the queue.
	var isActive: Bool {
		switch state {
		case .listing, .requested, .queuedByServer, .running, .recovering: true
		case .queued, .paused, .stopped, .disconnected, .finished: false
		}
	}

	var canPause: Bool {
		state == .running || state == .recovering
	}

	var canStart: Bool {
		switch state {
		case .queued, .paused, .stopped, .disconnected: true
		case .listing, .requested, .queuedByServer, .running, .recovering, .finished: false
		}
	}

	/// The part that is done, or `nil` if that is not known.
	var fraction: Double? {
		size > 0 && state != .listing ? min(Double(transferred) / Double(size), 1) : nil
	}

	/// The seconds that are left, as far as the speed tells.
	var remainingTime: TimeInterval? {
		speed > 0 ? Double(size - min(transferred, size)) / speed : nil
	}

	var averageSpeed: Double {
		duration > 0 ? Double(movedBytes) / duration : 0
	}

	// MARK: - Progress

	func change(to state: State, failure: String? = nil) {
		guard canChange(to: state) else { return }

		if self.state == .running, state != .running {
			stopMeasuring()
		}

		self.state = state
		self.failure = failure

		switch state {
		case .finished:
			complete(true)
		case .paused, .stopped, .disconnected:
			lossCount = 0
			complete(false)
		case .recovering:
			lossCount += 1
		case .queued, .listing, .requested, .queuedByServer, .running:
			break
		}
	}

	/// Work that was cancelled may still go on for a moment, but it must not wake up the transfer.
	private func canChange(to state: State) -> Bool {
		switch state {
		case .listing, .queuedByServer, .running, .recovering: isActive
		case .queued, .requested, .paused, .stopped, .disconnected, .finished: self.state != .finished
		}
	}

	private func complete(_ hasFinished: Bool) {
		completion?(hasFinished)
		completion = nil
	}

	/// Begins to collect the files of a folder.
	func startListing() {
		guard isActive else { return }

		items = nil
		fileCount = 0
		change(to: .listing)
	}

	func countListedFile() {
		fileCount += 1
	}

	func finishListing(_ listing: TransferListing) {
		guard isActive else { return }

		items = listing.items
		itemIndex = 0
		itemSize = listing.items.first?.size ?? 0
		finishedSize = listing.finishedSize
		fileCount = listing.items.count + listing.finishedCount
		finishedFileCount = listing.finishedCount
		skippedFileCount = listing.skippedCount
		size = listing.items.reduce(listing.finishedSize) { $0 &+ $1.size }
		transferred = finishedSize
		change(to: .requested)
	}

	/// Begins to move the content of the next file, whose size may be another one than in the list.
	func begin(size itemSize: UInt64, offset: UInt64, progress: TransferProgress) {
		guard isActive else { return }

		size = size &- self.itemSize &+ itemSize
		self.itemSize = itemSize
		self.progress = progress
		start = finishedSize &+ offset
		transferred = start
		samples = [(.now, transferred)]
		hasBegun = true
		noteArrival(of: offset)
		change(to: .running)
	}

	/// The part of the current file that the other side has, or everything that was loaded.
	func noteArrival(of offset: UInt64? = nil) {
		let position = offset.map { finishedSize &+ $0 } ?? transferred

		if position > arrived {
			arrived = position
			lossCount = 0
		}
	}

	/// Reads how far it is, and returns how much that is more than the last time.
	@discardableResult
	func measure() -> UInt64 {
		guard state == .running, let progress, let last = samples.last else { return 0 }

		let now = Date.now
		let newValue = start &+ progress.value
		let bytes = newValue - min(transferred, newValue)

		transferred = newValue
		movedBytes &+= bytes
		duration += max(now.timeIntervalSince(last.date), 0)
		samples.append((now, newValue))

		while samples.count > 2, now.timeIntervalSince(samples[1].date) > Self.speedInterval {
			samples.removeFirst()
		}

		let interval = now.timeIntervalSince(samples[0].date)

		speed = interval > 0 ? Double(newValue - min(samples[0].bytes, newValue)) / interval : 0

		return bytes
	}

	private func stopMeasuring() {
		progress = nil
		samples = []
		speed = 0
	}

	func finishItem(isConfirmed: Bool = true) {
		hasSentItem = false
		sentVersion = nil
		finishedSize &+= itemSize
		transferred = finishedSize
		finishedFileCount += 1

		if !isConfirmed {
			unconfirmedFileCount += 1
		}

		itemIndex += 1
		itemSize = currentItem?.size ?? 0
	}
}
