import AppKit
import OldArchive

/// The settings of Wired Client, as far as this application has them, too.
struct OldSettings {
	/// What the user can choose to import.
	enum Part: CaseIterable {
		case settings, bookmarks, trackers, certificates, passwords
	}

	private(set) var bookmarks: [OldBookmark] = []
	private(set) var trackers: [TrackerBookmark] = []
	/// The fingerprints of the trusted certificates.
	private(set) var certificates: [ServerAddress: String] = [:]

	private let values: Values

	/// Returns `nil` if there is nothing. What can't be read is left out.
	init?(_ preferences: [String: Any]?) {
		guard let preferences, preferences.keys.contains(where: { $0.hasPrefix("WC") }) else { return nil }

		values = Values(preferences)
		bookmarks = values.dictionaries("WCBookmarks").compactMap(OldBookmark.init).reduce(into: []) { bookmarks, new in
			if !bookmarks.contains(where: { $0.looksLike(new) }) {
				bookmarks.append(new)
			}
		}
		trackers = values.dictionaries("WCTrackerBookmarks").compactMap { values in
			guard let address = ServerAddress(values.string("Address") ?? "", of: .tracker) else { return nil }

			return TrackerBookmark(name: values.name ?? address.displayName(of: .tracker), address: address)
		}

		for (key, value) in preferences["WCCertificateFingerprints"] as? [String: Any] ?? [:] {
			if let address = ServerAddress(key), let fingerprint = value as? String, !fingerprint.isEmpty {
				certificates[address] = fingerprint
			}
		}
	}

	/// Changes the settings that the user has set in Wired Client. The others stay.
	@MainActor
	func apply(to settings: Settings) {
		if let nick = values.string("WCNick"), !nick.isEmpty {
			settings.profile.nick = nick
		}

		if let status = values.string("WCStatus") {
			settings.profile.status = status
		}

		if let image = values.string("WCCustomIcon").flatMap({ Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }), Icon(image) != nil {
			settings.profile.image = image
		}

		set(\.confirmsDisconnect, of: settings, to: "WCConfirmDisconnect")
		set(\.reconnectsAutomatically, of: settings, to: "WCAutoReconnect")
		set(\.checksResourceForks, of: settings, to: "WCCheckForResourceForks")
		set(\.removesFinishedTransfers, of: settings, to: "WCRemoveTransfers")
		// This is what Wired Client does unless the user has changed it.
		settings.queuesTransfers = values.bool("WCQueueTransfers") ?? true

		if let folder = values.string("WCDownloadFolder"), !folder.isEmpty {
			settings.downloadFolder = URL(filePath: (folder as NSString).expandingTildeInPath, directoryHint: .isDirectory)
		}

		if let style = values.number("WCFilesStyle") {
			settings.filesStyle = style == 1 ? .columns : .list
		}

		for values in values.dictionaries("WCIgnores") {
			let user = IgnoredUser(nick: values.string("Nick") ?? "", login: values.string("Login") ?? "", address: values.string("Address") ?? "")

			if !user.isEmpty, !settings.ignoredUsers.contains(user) {
				settings.ignoredUsers.append(user)
			}
		}

		applyChat(to: settings)
		applyEvents(to: settings)
	}

	@MainActor
	private func set(_ setting: ReferenceWritableKeyPath<Settings, Bool>, of settings: Settings, to key: String) {
		if let value = values.bool(key) {
			settings[keyPath: setting] = value
		}
	}

	@MainActor
	private func applyChat(to settings: Settings) {
		if let font: NSFont = values.archived("WCChatFont") {
			settings.chatAppearance.fontName = font.fontName
			settings.chatAppearance.textSize = font.pointSize
		}

		let textColor = values.color("WCChatTextColor"), backgroundColor = values.color("WCChatBackgroundColor")

		// These are the usual colors, with which Wired Client follows the system.
		if textColor?.resembles(.black) ?? true, backgroundColor?.resembles(.white) ?? true {
			settings.chatAppearance.textColor = nil
			settings.chatAppearance.backgroundColor = nil
		} else {
			settings.chatAppearance.textColor = textColor ?? .black
			settings.chatAppearance.backgroundColor = backgroundColor ?? .white
		}

		if let isShown = values.bool("WCTimestampChat") {
			let seconds = values.number("WCTimestampChatInterval") ?? 300

			settings.chatOptions.pauseMinutes = isShown ? Int(seconds.clamped(to: 60...7200) / 60) : nil
		}

		settings.chatOptions.showsTimes = values.bool("WCTimestampEveryLine") ?? settings.chatOptions.showsTimes
		settings.chatOptions.showsSmileys = values.bool("WCShowSmileys") ?? settings.chatOptions.showsSmileys

		for values in values.dictionaries("WCHighlights") {
			if let text = values.string("WCHighlightsPattern"), !text.isEmpty, !settings.chatOptions.highlights.contains(where: { $0.text == text }) {
				settings.chatOptions.highlights.append(Highlight(text: text, color: values.highlightColor))
			}
		}
	}

	@MainActor
	private func applyEvents(to settings: Settings) {
		let kinds: [EventKind] = [
			.connected, .disconnected, .error, .joined, .nickChanged, .left, .chat, .message, .news, .broadcast, .transferStarted,
			.transferFinished, .statusChanged, .highlight, .invitation,
		]
		let notified = values.numbers("WCNotificationEvents")

		// The events have the numbers from 1.
		for (index, kind) in kinds.enumerated() {
			var options = settings[kind]

			if let notified {
				options.notifies = notified.contains(Double(index + 1))
			}

			if let event = values.dictionaries("WCEvents").first(where: { $0.number("WCEventsEvent") == Double(index + 1) }) {
				options.sound = event.bool("WCEventsPlaySound") == true ? event.string("WCEventsSound") : nil
				options.bouncesInDock = event.bool("WCEventsBounceInDock") ?? false
				options.isShownInChat = kind.canBeShownInChat && event.bool("WCEventsPostInChat") ?? options.isShownInChat

				if event.bool("WCEventsShowDialog") == true, kind == .message || kind == .broadcast {
					settings.opensMessages = true
				}
			}

			if options != settings[kind] {
				settings[kind] = options
			}
		}
	}
}

/// Values of preferences, which may have any type.
private struct Values {
	private let dictionary: [String: Any]

	init(_ dictionary: [String: Any]) {
		self.dictionary = dictionary
	}

	func string(_ key: String) -> String? {
		dictionary[key] as? String
	}

	func number(_ key: String) -> Double? {
		((dictionary[key] as? NSNumber)?.doubleValue ?? string(key).flatMap(Double.init)).flatMap { $0.isFinite ? $0 : nil }
	}

	func bool(_ key: String) -> Bool? {
		number(key).map { $0 != 0 }
	}

	func numbers(_ key: String) -> [Double]? {
		(dictionary[key] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue }
	}

	func dictionaries(_ key: String) -> [Values] {
		(dictionary[key] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).map(Values.init) }
	}

	func archived<Object: NSObject>(_ key: String) -> Object? {
		(dictionary[key] as? Data).flatMap { WMUnarchiveObject(Object.self, $0) as? Object }
	}

	func color(_ key: String) -> ChatAppearance.Color? {
		(archived(key) as NSColor?)?.usingColorSpace(.sRGB).map(ChatAppearance.Color.init)
	}

	var name: String? {
		string("Name").flatMap { $0.isEmpty ? nil : $0 }
	}

	/// The color of a highlight, which is saved as "NSColor hue saturation brightness alpha".
	var highlightColor: ChatAppearance.Color {
		let fields = string("WCHighlightsColor")?.split(separator: " ") ?? []
		let numbers = fields.dropFirst().compactMap { Double($0) }.filter(\.isFinite).map { $0.clamped(to: 0...1) }

		guard fields.first == "NSColor", numbers.count == 4 else { return ChatAppearance.Color(red: 1, green: 0.8, blue: 0) }

		return ChatAppearance.Color(NSColor(calibratedHue: numbers[0], saturation: numbers[1], brightness: numbers[2], alpha: 1))
	}
}

private extension OldBookmark {
	/// Whether the user could not tell them apart.
	func looksLike(_ other: Self) -> Bool {
		var bookmark = other.bookmark

		bookmark.id = self.bookmark.id

		return bookmark == self.bookmark
	}

	init?(_ values: Values) {
		guard let address = ServerAddress(values.string("Address") ?? "") else { return nil }

		let login = values.string("Login") ?? ""

		bookmark = Bookmark(name: values.name ?? address.displayName, address: address, login: login.isEmpty ? Credentials.guest : login,
			reconnectsAutomatically: values.bool("AutoReconnect") ?? false, connectsAtStart: values.bool("AutoJoin") ?? false,
			nick: values.string("Nick") ?? "", status: values.string("Status") ?? "")
		identifier = values.string("Identifier") ?? ""
		password = values.string("Password")
		savedLogin = login
	}
}

private extension ChatAppearance.Color {
	static let black = Self(red: 0, green: 0, blue: 0)
	static let white = Self(red: 1, green: 1, blue: 1)

	/// Colors differ slightly after they were converted.
	func resembles(_ other: Self) -> Bool {
		[(red, other.red), (green, other.green), (blue, other.blue)].allSatisfy { abs($0 - $1) < 0.02 }
	}
}
