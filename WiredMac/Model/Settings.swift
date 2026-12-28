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
	struct Color: Codable, Hashable, Sendable {
		var red: Double
		var green: Double
		var blue: Double
	}

	/// `nil` for the font of the system.
	var fontName: String?
	var textSize = 15.0
	var textColor: Color?
	var backgroundColor: Color?
	/// One line for each message, without pictures.
	var isCompact = false

	static let textSizes = 9.0...36
}

/// What the chat shows besides the text.
struct ChatOptions: Codable, Equatable, Sendable {
	/// Whether each line of a compact chat begins with the time.
	var showsTimes = false
	/// After how many minutes of silence the time is shown, or `nil`.
	var pauseMinutes: Int?
	/// Whether smileys such as :-) become pictures.
	var showsSmileys = false
	var highlights: [Highlight] = []

	static let pauses = 1...120
}

/// A word that gets a colour, and events of its own.
struct Highlight: Codable, Hashable, Sendable, Identifiable {
	var id = UUID()
	var text: String
	var color: ChatAppearance.Color
}

/// Somebody whose chat and messages are not shown. Empty fields fit anybody, but not all of them can be empty.
struct IgnoredUser: Codable, Equatable, Sendable {
	var nick: String
	var login: String
	var address: String

	var isEmpty: Bool {
		nick.isEmpty && login.isEmpty && address.isEmpty
	}
}

/// How far a guest has read the stored chat of a server, which only remembers it for members.
struct ReadMarker: Codable, Equatable, Sendable {
	/// The data of the server that the number belongs to.
	var store: String
	var entryID: EntryID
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
		static let chatOptions = "ChatOptions"
		static let pictureOptions = "PictureOptions"
		static let replacesEmojiNames = "ReplacesEmojiNames"
		static let events = "Events"
		static let opensMessages = "OpensMessages"
		static let reconnectsAutomatically = "ReconnectsAutomatically"
		static let checksResourceForks = "ChecksResourceForks"
		static let savesRichText = "SavesRichText"
		static let offeredImport = "OfferedImport"
		static let ignoredUsers = "IgnoredUsers"
		static let confirmsDisconnect = "ConfirmsDisconnect"
		static let filesStyle = "FilesStyle"
		static let fileOrder = "FileOrder"
		static let downloadFolder = "DownloadFolder"
		static let queuesTransfers = "QueuesTransfers"
		static let removesFinishedTransfers = "RemovesFinishedTransfers"
		static let statistics = "Statistics"
		static let widths = "Widths"
		static let readMarkers = "ReadMarkers"
		static let seenBulletins = "SeenBulletins"
		static let lastVisits = "LastVisits"
		static let applications = "Applications"
		static let seenPages = "SeenPages"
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
		didSet {
			let valid = chatAppearance.valid

			// This is also what the text view gets.
			if valid != chatAppearance {
				chatAppearance = valid
			}

			save(valid, for: Key.chatAppearance)
		}
	}

	var chatOptions: ChatOptions {
		didSet { save(chatOptions.valid, for: Key.chatOptions) }
	}

	var pictureOptions: PictureOptions {
		didSet { save(pictureOptions, for: Key.pictureOptions) }
	}

	/// Whether :smile: becomes an emoji where text is written.
	var replacesEmojiNames: Bool {
		didSet { defaults.set(replacesEmojiNames, forKey: Key.replacesEmojiNames) }
	}

	/// What happens at which event. Events that are missing do what is usual.
	private var events: [String: EventOptions] {
		didSet { save(events, for: Key.events) }
	}

	/// Whether messages and broadcasts are shown at once.
	var opensMessages: Bool {
		didSet { defaults.set(opensMessages, forKey: Key.opensMessages) }
	}

	/// Whether to connect again to all servers when the connection is lost, not only to some bookmarks.
	var reconnectsAutomatically: Bool {
		didSet { defaults.set(reconnectsAutomatically, forKey: Key.reconnectsAutomatically) }
	}

	/// Whether to warn before files lose their resource forks.
	var checksResourceForks: Bool {
		didSet { defaults.set(checksResourceForks, forKey: Key.checksResourceForks) }
	}

	/// Whether chats were saved with their look the last time.
	var savesRichText: Bool {
		didSet { defaults.set(savesRichText, forKey: Key.savesRichText) }
	}

	/// Whether the user was asked about the settings of Wired Classic.
	var offeredImport: Bool {
		didSet { defaults.set(offeredImport, forKey: Key.offeredImport) }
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

	/// The widths of columns and parts of the window that the user has changed, by their names.
	var widths: [String: Double] {
		didSet { save(widths, for: Key.widths) }
	}

	/// By the address of the server.
	var readMarkers: [String: ReadMarker] {
		didSet { save(readMarkers, for: Key.readMarkers) }
	}

	/// The last bulletin that a guest has seen, by the address of the server.
	var seenBulletins: [String: ReadMarker] {
		didSet { save(seenBulletins, for: Key.seenBulletins) }
	}

	/// When the visits of servers that don't know it began, by the login and the address.
	var lastVisits: [String: Date] {
		didSet { save(lastVisits, for: Key.lastVisits) }
	}

	/// When the user has applied for accounts that nobody has approved yet, by the login and the address.
	var applications: [String: Date] {
		didSet { save(applications, for: Key.applications) }
	}

	/// The last page to the sysop that the user has seen, by the address of the server.
	var seenPages: [String: ReadMarker] {
		didSet { save(seenPages, for: Key.seenPages) }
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
		chatAppearance = (Self.decode(defaults.data(forKey: Key.chatAppearance)) ?? ChatAppearance()).valid
		chatOptions = (Self.decode(defaults.data(forKey: Key.chatOptions)) ?? ChatOptions()).valid
		pictureOptions = Self.decode(defaults.data(forKey: Key.pictureOptions)) ?? PictureOptions()
		replacesEmojiNames = defaults.object(forKey: Key.replacesEmojiNames) as? Bool ?? true

		var events: [String: EventOptions] = Self.decode(defaults.data(forKey: Key.events)) ?? [:]

		// At first, there was one choice for the public chat and private ones.
		events[EventKind.privateChat.rawValue] = events[EventKind.privateChat.rawValue] ?? events[EventKind.chat.rawValue]
		self.events = events
		opensMessages = defaults.bool(forKey: Key.opensMessages)
		reconnectsAutomatically = defaults.bool(forKey: Key.reconnectsAutomatically)
		checksResourceForks = defaults.object(forKey: Key.checksResourceForks) as? Bool ?? true
		savesRichText = defaults.bool(forKey: Key.savesRichText)
		offeredImport = defaults.bool(forKey: Key.offeredImport)
		ignoredUsers = Self.decode(defaults.data(forKey: Key.ignoredUsers)) ?? []
		confirmsDisconnect = defaults.object(forKey: Key.confirmsDisconnect) as? Bool ?? true
		filesStyle = defaults.string(forKey: Key.filesStyle).flatMap(FilesStyle.init) ?? .list
		fileOrder = Self.decode(defaults.data(forKey: Key.fileOrder)) ?? FileOrder()
		downloadFolder = defaults.string(forKey: Key.downloadFolder).map { URL(filePath: $0, directoryHint: .isDirectory) } ?? .downloadsDirectory
		queuesTransfers = defaults.bool(forKey: Key.queuesTransfers)
		removesFinishedTransfers = defaults.bool(forKey: Key.removesFinishedTransfers)
		widths = Self.decode(defaults.data(forKey: Key.widths)) ?? [:]
		readMarkers = Self.decode(defaults.data(forKey: Key.readMarkers)) ?? [:]
		seenBulletins = Self.decode(defaults.data(forKey: Key.seenBulletins)) ?? [:]
		lastVisits = Self.decode(defaults.data(forKey: Key.lastVisits)) ?? [:]
		applications = Self.decode(defaults.data(forKey: Key.applications)) ?? [:]
		seenPages = Self.decode(defaults.data(forKey: Key.seenPages)) ?? [:]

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

	subscript(event: EventKind) -> EventOptions {
		get { events[event.rawValue] ?? event.usualOptions }
		set {
			// Otherwise the next start would take this for a choice from before there was an event for private chats.
			if event == .chat {
				events[EventKind.privateChat.rawValue] = self[.privateChat]
			}

			events[event.rawValue] = newValue
		}
	}

	/// The profile for a server, which can have a nick and status of its own.
	func profile(for bookmarkID: Bookmark.ID?) -> Profile {
		let bookmark = bookmarks.first { $0.id == bookmarkID }
		var profile = profile

		if let nick = bookmark?.nick, !nick.isEmpty {
			profile.nick = nick
		} else if profile.nick.isEmpty {
			profile.nick = NSUserName()
		}

		if let status = bookmark?.status, !status.isEmpty {
			profile.status = status
		}

		return profile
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

/// Numbers from the preferences or an import can be anything, also none, which can neither be drawn nor saved.
extension ChatAppearance {
	fileprivate var valid: Self {
		var result = self

		result.textSize = textSize.isFinite ? textSize.clamped(to: Self.textSizes) : Self().textSize
		result.textColor = textColor?.valid
		result.backgroundColor = backgroundColor?.valid

		return result
	}
}

extension ChatAppearance.Color {
	var valid: Self {
		func component(_ value: Double) -> Double {
			value.isFinite ? value.clamped(to: 0...1) : 0
		}

		return Self(red: component(red), green: component(green), blue: component(blue))
	}
}

extension ChatOptions {
	fileprivate var valid: Self {
		var result = self

		result.pauseMinutes = pauseMinutes?.clamped(to: Self.pauses)

		for index in highlights.indices {
			result.highlights[index].color = highlights[index].color.valid
		}

		return result
	}
}

extension Comparable {
	func clamped(to range: ClosedRange<Self>) -> Self {
		min(max(self, range.lowerBound), range.upperBound)
	}
}

extension Array where Element: Identifiable {
	/// The element with the same ID. A view may still read or change it once after it was removed.
	subscript(like element: Element) -> Element {
		get { first { $0.id == element.id } ?? element }
		set {
			if let index = firstIndex(where: { $0.id == element.id }) {
				self[index] = newValue
			}
		}
	}
}
