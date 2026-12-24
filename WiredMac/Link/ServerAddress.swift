import Foundation

struct ServerAddress: Hashable, Codable, Sendable {
	static let defaultPort = 2000

	var host: String
	var port = defaultPort
}

extension ServerAddress {
	/// Reads "host", "host:port", an IPv6 address, with brackets if there is a port, or a wired:// URL without a login.
	init?(_ text: String) {
		var text = text.trimmingCharacters(in: .whitespacesAndNewlines)

		if text.count(where: { $0 == ":" }) > 1, !text.contains("["), !text.contains("/") {
			text = "[\(text)]"
		}

		if !text.contains("://") {
			text = "wired://\(text)"
		}

		guard let components = URLComponents(string: text), components.scheme?.lowercased() == "wired", components.user == nil,
			let host = components.host?.trimmingCharacters(in: ["[", "]"]), !host.isEmpty,
			(1...65535).contains(components.port ?? Self.defaultPort) else { return nil }

		self.init(host: host, port: components.port ?? Self.defaultPort)
	}

	/// The address with its port.
	var hostAndPort: String {
		(host.contains(":") ? "[\(host)]" : host) + ":\(port)"
	}

	/// The address as people write it.
	var displayName: String {
		port == Self.defaultPort ? host : hostAndPort
	}
}
