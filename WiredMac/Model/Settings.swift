import Foundation
import Observation

/// What the user of the client tells others.
struct Profile: Codable, Equatable, Sendable {
	var nick: String
	var status: String
	var image: Data?
}

/// How the chat looks. Colours that are not set follow the system.
struct ChatAppearance: Codable, Equatable, Sendable {
	struct Color: Codable, Equatable, Sendable {
		var red: Double
		var green: Double
		var blue: Double
	}

	/// `nil` for the font of the system.
	var fontName: String?
	var textSize = 14.0
	var textColor: Color?
	var backgroundColor: Color?
	/// One line for each message, without pictures.
	var isCompact = false
}

/// Somebody whose chat and messages are not shown. Empty fields fit anybody.
struct IgnoredUser: Codable, Equatable, Sendable {
	var nick: String
	var login: String
	var address: String
}

enum FilesStyle: String {
	case list, columns
}

/// The settings of the user, saved in the preferences when they change.
@MainActor @Observable
final class Settings {
	private enum Key {
		static let profile = "Profile"
		static let bookmarks = "Bookmarks"
		static let trackers = "Trackers"
		static let chatAppearance = "ChatAppearance"
		static let ignoredUsers = "IgnoredUsers"
		static let confirmsDisconnect = "ConfirmsDisconnect"
		static let filesStyle = "FilesStyle"
		static let fileOrder = "FileOrder"
		static let downloadFolder = "DownloadFolder"
		static let queuesTransfers = "QueuesTransfers"
		static let removesFinishedTransfers = "RemovesFinishedTransfers"
		static let statistics = "Statistics"
	}

	var profile: Profile {
		didSet { save(profile, for: Key.profile) }
	}

	var bookmarks: [Bookmark] {
		didSet { save(bookmarks) }
	}

	var trackers: [TrackerBookmark] {
		didSet { save(trackers, for: Key.trackers) }
	}

	var chatAppearance: ChatAppearance {
		didSet { save(chatAppearance, for: Key.chatAppearance) }
	}

	var ignoredUsers: [IgnoredUser] {
		didSet { save(ignoredUsers, for: Key.ignoredUsers) }
	}

	var confirmsDisconnect: Bool {
		didSet { defaults.set(confirmsDisconnect, forKey: Key.confirmsDisconnect) }
	}

	var filesStyle: FilesStyle {
		didSet { defaults.set(filesStyle.rawValue, forKey: Key.filesStyle) }
	}

	var fileOrder: FileOrder {
		didSet { save(fileOrder, for: Key.fileOrder) }
	}

	var downloadFolder: URL {
		didSet { defaults.set(downloadFolder.path, forKey: Key.downloadFolder) }
	}

	/// Whether there is only one download and one upload of a server at a time.
	var queuesTransfers: Bool {
		didSet { defaults.set(queuesTransfers, forKey: Key.queuesTransfers) }
	}

	var removesFinishedTransfers: Bool {
		didSet { defaults.set(removesFinishedTransfers, forKey: Key.removesFinishedTransfers) }
	}

	@ObservationIgnored private(set) lazy var statistics = Statistics(Self.decode(defaults.data(forKey: Key.statistics)) ?? Statistics.Values()) { [weak self] in
		self?.save($0, for: Key.statistics)
	}

	@ObservationIgnored private let defaults: UserDefaults
	/// Saved bookmarks that could not be read, for example those of a newer version. They are kept.
	@ObservationIgnored private let unreadableBookmarks: [Any]

	init(defaults: UserDefaults) {
		self.defaults = defaults
		profile = Self.decode(defaults.data(forKey: Key.profile)) ?? Profile(nick: NSUserName(), status: "")
		trackers = Self.decode(defaults.data(forKey: Key.trackers)) ?? []
		chatAppearance = Self.decode(defaults.data(forKey: Key.chatAppearance)) ?? ChatAppearance()
		ignoredUsers = Self.decode(defaults.data(forKey: Key.ignoredUsers)) ?? []
		confirmsDisconnect = defaults.object(forKey: Key.confirmsDisconnect) as? Bool ?? true
		filesStyle = defaults.string(forKey: Key.filesStyle).flatMap(FilesStyle.init) ?? .list
		fileOrder = Self.decode(defaults.data(forKey: Key.fileOrder)) ?? FileOrder()
		downloadFolder = defaults.string(forKey: Key.downloadFolder).map { URL(filePath: $0, directoryHint: .isDirectory) } ?? .downloadsDirectory
		queuesTransfers = defaults.bool(forKey: Key.queuesTransfers)
		removesFinishedTransfers = defaults.bool(forKey: Key.removesFinishedTransfers)

		var bookmarks: [Bookmark] = []
		var unreadableBookmarks: [Any] = []

		for item in Self.list(defaults.data(forKey: Key.bookmarks)) ?? [] {
			if let bookmark: Bookmark = Self.decode(try? JSONSerialization.data(withJSONObject: item, options: .fragmentsAllowed)) {
				bookmarks.append(bookmark)
			} else {
				unreadableBookmarks.append(item)
			}
		}

		self.bookmarks = bookmarks
		self.unreadableBookmarks = unreadableBookmarks
	}

	private func save<Value: Codable>(_ value: Value, for key: String) {
		if Self.decode(defaults.data(forKey: key)) as Value? == nil {
			keepUnreadableValue(of: key)
		}

		defaults.set(Self.encode(value), forKey: key)
	}

	private func save(_ bookmarks: [Bookmark]) {
		if Self.list(defaults.data(forKey: Key.bookmarks)) == nil {
			keepUnreadableValue(of: Key.bookmarks)
		}

		guard let items = Self.list(Self.encode(bookmarks)),
			let data = try? JSONSerialization.data(withJSONObject: items + unreadableBookmarks) else {
			preconditionFailure("The bookmarks can't be encoded")
		}

		defaults.set(data, forKey: Key.bookmarks)
	}

	/// Moves a value that is about to be replaced to a key of its own.
	private func keepUnreadableValue(of key: String) {
		guard let value = defaults.object(forKey: key) else { return }

		let otherKey = "Unreadable\(key)"

		defaults.set((defaults.array(forKey: otherKey) ?? []) + [value], forKey: otherKey)
	}

	private static func list(_ data: Data?) -> [Any]? {
		data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [Any] }
	}

	private static func decode<Value: Decodable>(_ data: Data?) -> Value? {
		data.flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
	}

	private static func encode(_ value: some Encodable) -> Data {
		do {
			return try JSONEncoder().encode(value)
		} catch {
			preconditionFailure("\(value) can't be encoded: \(error)")
		}
	}
}
