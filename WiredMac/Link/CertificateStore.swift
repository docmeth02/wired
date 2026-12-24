import Foundation

/// The certificates of the servers, which are trusted on first use, in the preferences of an application.
actor CertificateStore {
	private let preferencesKey = "CertificateFingerprints" as CFString
	private let applicationID: CFString

	init(applicationID: String) {
		self.applicationID = applicationID as CFString
	}

	/// Remembers the certificate of a new server, and throws if a known server has another one than before.
	/// Returns whether the server is new.
	func check(_ fingerprint: String, of address: ServerAddress) throws(LinkError) -> Bool {
		guard let known = try fingerprints()[Self.key(for: address)] else {
			try remember(fingerprint, of: address)

			return true
		}

		guard known == fingerprint else {
			throw .certificateChanged(CertificateChange(address: address, knownFingerprint: known, newFingerprint: fingerprint))
		}

		return false
	}

	func accept(_ change: CertificateChange) throws(LinkError) {
		try remember(change.newFingerprint, of: change.address)
	}

	private func remember(_ fingerprint: String, of address: ServerAddress) throws(LinkError) {
		let previous = try fingerprints()
		let changed = previous.merging([Self.key(for: address): fingerprint]) { $1 }

		CFPreferencesSetAppValue(preferencesKey, changed as CFDictionary, applicationID)

		guard CFPreferencesAppSynchronize(applicationID) else {
			CFPreferencesSetAppValue(preferencesKey, previous as CFDictionary, applicationID)

			throw .certificatesNotAccessible
		}
	}

	private func fingerprints() throws(LinkError) -> [String: String] {
		guard let value = CFPreferencesCopyAppValue(preferencesKey, applicationID) else { return [:] }
		guard let fingerprints = value as? [String: String] else { throw .certificatesNotAccessible }

		return fingerprints
	}

	private static func key(for address: ServerAddress) -> String {
		address.hostAndPort.lowercased()
	}
}
