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
		didSet { save(profile, for: Key.profile) }
	}

	var bookmarks: [Bookmark] {
		didSet { save(bookmarks, for: Key.bookmarks) }
	}

	@ObservationIgnored private let defaults: UserDefaults

	init(defaults: UserDefaults) {
		self.defaults = defaults
		profile = Self.load(Key.profile, from: defaults) ?? Profile(nick: NSUserName(), status: "")
		bookmarks = Self.load(Key.bookmarks, from: defaults) ?? []
	}

	private static func load<Value: Decodable>(_ key: String, from defaults: UserDefaults) -> Value? {
		defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
	}

	private func save(_ value: some Encodable, for key: String) {
		do {
			defaults.set(try JSONEncoder().encode(value), forKey: key)
		} catch {
			preconditionFailure("\(key) can't be encoded: \(error)")
		}
	}
}
