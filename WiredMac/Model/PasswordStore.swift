import Foundation
import Security

/// Keeps the passwords of the bookmarks. Each belongs to the server and login that the bookmark had when it was saved,
/// and while the bookmark has others, there is none.
protocol PasswordStore: Sendable {
	func password(for bookmark: Bookmark) async throws -> String
	func setPassword(_ password: String, for bookmark: Bookmark) async throws
}

struct KeychainError: LocalizedError {
	var status: OSStatus

	var errorDescription: String? { String(localized: "Keychain Not Available") }
	var failureReason: String? { SecCopyErrorMessageString(status, nil) as String? }
}

struct KeychainTimeout: LocalizedError {
	var errorDescription: String? { String(localized: "Keychain Not Available") }
	var failureReason: String? { String(localized: "The keychain did not answer in time.") }
}

/// The keychain may ask the user, so it blocks a thread of its own.
struct Keychain: PasswordStore {
	let service: String

	/// Returns an empty string if there is no password.
	func password(for bookmark: Bookmark) async throws -> String {
		try await runInThread {
			// Both come from one query, because the item may be changed at any time.
			let parts = query(for: bookmark).merging([kSecReturnAttributes: true, kSecReturnData: true]) { $1 }
			var result: CFTypeRef?
			let status = SecItemCopyMatching(parts as CFDictionary, &result)

			guard status != errSecItemNotFound else { return "" }
			guard status == errSecSuccess, let item = result as? [CFString: Any], let password = item[kSecValueData] as? Data else {
				throw KeychainError(status: status)
			}

			// The first versions didn't save whom a password is for.
			if let owner = item[kSecAttrGeneric] as? Data, !owner.isEmpty {
				guard owner == Data(bookmark.passwordOwner.utf8) else { return "" }
			} else {
				SecItemUpdate(query(for: bookmark) as CFDictionary, [kSecAttrGeneric: Data(bookmark.passwordOwner.utf8)] as CFDictionary)
			}

			return String(decoding: password, as: UTF8.self)
		}
	}

	/// An empty password removes the item.
	func setPassword(_ password: String, for bookmark: Bookmark) async throws {
		try await runInThread {
			let query = query(for: bookmark)

			guard !password.isEmpty else {
				let status = SecItemDelete(query as CFDictionary)

				guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }

				return
			}

			// The old password must not be gone if the new one can't be saved.
			let item: [CFString: Any] = [
				kSecValueData: Data(password.utf8),
				kSecAttrLabel: bookmark.name,
				kSecAttrGeneric: Data(bookmark.passwordOwner.utf8),
			]
			var status = SecItemUpdate(query as CFDictionary, item as CFDictionary)

			if status == errSecItemNotFound {
				status = SecItemAdd(query.merging(item) { $1 } as CFDictionary, nil)
			}

			guard status == errSecSuccess else { throw KeychainError(status: status) }
		}
	}

	private func query(for bookmark: Bookmark) -> [CFString: Any] {
		[kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: bookmark.id.uuidString]
	}
}
