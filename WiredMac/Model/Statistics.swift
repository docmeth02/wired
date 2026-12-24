import Foundation

/// Counts what the user does with this client, for `/stats`.
@MainActor
final class Statistics {
	struct Values: Codable, Equatable {
		var downloaded: UInt64 = 0
		var uploaded: UInt64 = 0
		/// Bytes per second.
		var maximumDownloadSpeed = 0.0
		var maximumUploadSpeed = 0.0
		/// The bytes of chat, said and received.
		var chat: UInt64 = 0
		/// The time with a connection to at least one server.
		var online: TimeInterval = 0
		var receivedMessages = 0
		var sentMessages = 0
	}

	private static let saveDelay = Duration.seconds(2)

	private(set) var values: Values {
		didSet { saveLater() }
	}

	private let save: (Values) -> Void
	private var pendingSave: Task<Void, Never>?
	private var connectionCount = 0
	private var onlineSince: Date?

	init(_ values: Values, save: @escaping (Values) -> Void) {
		self.values = values
		self.save = save
	}

	func add(_ bytes: UInt64, speed: Double, to direction: Transfer.Direction) {
		switch direction {
		case .download:
			values.downloaded &+= bytes
			values.maximumDownloadSpeed = max(values.maximumDownloadSpeed, speed)
		case .upload:
			values.uploaded &+= bytes
			values.maximumUploadSpeed = max(values.maximumUploadSpeed, speed)
		}
	}

	func addChat(_ text: String) {
		values.chat &+= UInt64(text.utf8.count)
	}

	func addReceivedMessage() {
		values.receivedMessages += 1
	}

	func addSentMessage() {
		values.sentMessages += 1
	}

	func connectionBegan() {
		connectionCount += 1

		if onlineSince == nil {
			onlineSince = .now
		}
	}

	func connectionEnded() {
		connectionCount -= 1
		countOnlineTime()

		if connectionCount == 0 {
			onlineSince = nil
		}
	}

	private func countOnlineTime() {
		guard let start = onlineSince else { return }

		let now = Date.now

		values.online += max(now.timeIntervalSince(start), 0)
		onlineSince = now
	}

	/// Many changes at once are saved together.
	private func saveLater() {
		guard pendingSave == nil else { return }

		pendingSave = Task {
			try? await Task.sleep(for: Self.saveDelay)
			saveNow()
		}
	}

	func saveNow() {
		pendingSave?.cancel()
		pendingSave = nil
		save(values)
	}

	/// "14.7 MB downloaded, 391 KB/s max download speed, …"
	func text() -> String {
		countOnlineTime()

		let online = Duration.seconds(values.online).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated))

		return [
			String(localized: "\(values.downloaded.byteDescription) downloaded"),
			String(localized: "\(UInt64(values.maximumDownloadSpeed).byteDescription)/s max download speed"),
			String(localized: "\(values.uploaded.byteDescription) uploaded"),
			String(localized: "\(UInt64(values.maximumUploadSpeed).byteDescription)/s max upload speed"),
			String(localized: "\(values.chat.byteDescription) chat"),
			String(localized: "\(online) online"),
			String(localized: "\(values.receivedMessages) messages received"),
			String(localized: "\(values.sentMessages) messages sent"),
		].joined(separator: ", ")
	}
}
