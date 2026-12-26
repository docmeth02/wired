import Foundation

struct ServerAddress: Hashable, Sendable {
	/// What answers at an address.
	enum Service: String, CaseIterable {
		case server = "wired"
		case tracker = "wiredtracker"

		var defaultPort: Int {
			switch self {
			case .server: 2000
			case .tracker: 2002
			}
		}
	}

	static let defaultPort = Service.server.defaultPort
	private static let ports = 1...65535

	var host: String
	var port = defaultPort
}

extension ServerAddress: Codable {
	init(from decoder: any Decoder) throws {
		let values = try decoder.container(keyedBy: CodingKeys.self)

		host = try values.decode(String.self, forKey: .host)
		port = try values.decode(Int.self, forKey: .port)

		guard Self.ports.contains(port) else {
			throw DecodingError.dataCorruptedError(forKey: .port, in: values, debugDescription: "There is no port \(port)")
		}
	}
}

extension ServerAddress {
	/// Reads "host", "host:port", an IPv6 address, with brackets if there is a port, or a URL without a login, whose
	/// scheme fits the service.
	init?(_ text: String, of service: Service = .server) {
		var text = text.trimmingCharacters(in: .whitespacesAndNewlines)

		if text.count(where: { $0 == ":" }) > 1, !text.contains("["), !text.contains("/") {
			text = "[\(text)]"
		}

		if !text.contains("://") {
			text = "\(service.rawValue)://\(text)"
		}

		guard let components = URLComponents(string: text), components.scheme?.lowercased() == service.rawValue, components.user == nil,
			let host = components.host?.trimmingCharacters(in: ["[", "]"]), !host.isEmpty,
			Self.ports.contains(components.port ?? service.defaultPort) else { return nil }

		self.init(host: host, port: components.port ?? service.defaultPort)
	}

	/// The address with its port.
	var hostAndPort: String {
		"\(urlHost):\(port)"
	}

	/// The same for all ways to write a host.
	var key: String {
		hostAndPort.lowercased()
	}

	var url: String {
		"wired://\(port == Self.defaultPort ? urlHost : hostAndPort)/"
	}

	/// An IPv6 address is in brackets within a URL.
	private var urlHost: String {
		host.contains(":") ? "[\(host)]" : host
	}

	/// The address as people write it.
	var displayName: String {
		displayName(of: .server)
	}

	func displayName(of service: Service) -> String {
		port == service.defaultPort ? host : hostAndPort
	}
}
