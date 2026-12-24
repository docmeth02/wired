import Foundation
import Observation

/// What the user of the client tells others.
struct Profile: Codable, Equatable, Sendable {
	var nick: String
	var status: String
}

/// The settings of the user, saved in the preferences when they change.
@MainActor @Observable
final class Settings {
	private enum Key {
		static let profile = "Profile"
		static let bookmarks = "Bookmarks"
	}

	var profile: Profile {
		didSet { save(profile) }
	}

	var bookmarks: [Bookmark] {
		didSet { save(bookmarks) }
	}

	@ObservationIgnored private let defaults: UserDefaults
	/// Saved bookmarks that could not be read, for example those of a newer version. They are kept.
	@ObservationIgnored private let unreadableBookmarks: [Any]

	init(defaults: UserDefaults) {
		self.defaults = defaults
		profile = Self.decode(defaults.data(forKey: Key.profile)) ?? Profile(nick: NSUserName(), status: "")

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

	private func save(_ profile: Profile) {
		if Self.decode(defaults.data(forKey: Key.profile)) as Profile? == nil {
			keepUnreadableValue(of: Key.profile)
		}

		defaults.set(Self.encode(profile), forKey: Key.profile)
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
