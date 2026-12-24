import Foundation
import Security

/// Keeps the passwords of the bookmarks.
@MainActor
protocol PasswordStore {
	func password(for bookmark: Bookmark) throws -> String
	func setPassword(_ password: String, for bookmark: Bookmark) throws
}

struct KeychainError: LocalizedError {
	var status: OSStatus

	var errorDescription: String? { String(localized: "Keychain Not Available") }
	var failureReason: String? { SecCopyErrorMessageString(status, nil) as String? }
}

struct Keychain: PasswordStore {
	let service: String

	/// Returns an empty string if there is no password.
	func password(for bookmark: Bookmark) throws -> String {
		var result: CFTypeRef?
		let status = SecItemCopyMatching(query(for: bookmark).merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)

		guard status != errSecItemNotFound else { return "" }
		guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }

		return String(decoding: data, as: UTF8.self)
	}

	/// An empty password removes the item.
	func setPassword(_ password: String, for bookmark: Bookmark) throws {
		var status = SecItemDelete(query(for: bookmark) as CFDictionary)

		if !password.isEmpty, status == errSecSuccess || status == errSecItemNotFound {
			let item = query(for: bookmark).merging([kSecValueData: Data(password.utf8), kSecAttrLabel: bookmark.name]) { $1 }

			status = SecItemAdd(item as CFDictionary, nil)
		}

		guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
	}

	private func query(for bookmark: Bookmark) -> [CFString: Any] {
		[kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: bookmark.id.uuidString]
	}
}
