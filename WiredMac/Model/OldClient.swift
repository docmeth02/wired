import AppKit
import Security

/// A bookmark of the original Wired Classic, which was called Wired Client until 1.4.1, with what is needed to find its password.
struct OldBookmark: Equatable, Sendable {
	var bookmark: Bookmark
	/// The path and account of the item in the keychain.
	var identifier: String
	var savedLogin: String
	/// Very old versions had the password in the preferences.
	var password: String?
}

/// Where the settings of the original Wired Classic come from. They are only read. Tests must not use the real ones.
protocol OldClient: Sendable {
	func preferences() -> [String: Any]
	/// Returns `nil` if there is no password, and throws if the user does not allow to read it.
	func password(for bookmark: OldBookmark) async throws -> String?
}

struct InstalledOldClient: OldClient {
	static let identifier = "com.zanka.WiredClient"

	func preferences() -> [String: Any] {
		CFPreferencesCopyMultiple(nil, Self.identifier as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String: Any] ?? [:]
	}

	/// The item belongs to the other application, so the system asks the user first.
	func password(for bookmark: OldBookmark) async throws -> String? {
		if let password = bookmark.password { return password }

		return try await runInThread {
			var result: CFTypeRef?
			let status = SecItemCopyMatching(query(for: bookmark) as CFDictionary, &result)

			guard status != errSecItemNotFound else { return nil }
			guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }

			return String(decoding: data, as: UTF8.self)
		}
	}

	private func query(for bookmark: OldBookmark) -> [CFString: Any] {
		let address = bookmark.bookmark.address
		var query: [CFString: Any] = [
			kSecClass: kSecClassInternetPassword, kSecAttrServer: address.host, kSecAttrAccount: bookmark.savedLogin,
			kSecAttrPath: bookmark.identifier, kSecReturnData: true,
		]

		if address.port != ServerAddress.defaultPort {
			query[kSecAttrPort] = address.port
		}

		return query
	}
}
