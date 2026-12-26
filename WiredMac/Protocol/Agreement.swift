/// Something beyond Wired 1.1 that a client and a server can agree to use, by its name in the protocol.
enum Capability: String, CaseIterable, Sendable {
	/// The server tells which request a transfer belongs to, and how it has ended.
	case transfers

	/// The highest version that this client implements.
	var version: Int {
		switch self {
		case .transfers: 1
		}
	}
}

/// What this client and a server for Wired 1.2 have agreed on. Without it, both use Wired 1.1.
struct Agreement: Equatable, Sendable {
	/// What the server says about itself, which can change later.
	struct Parameters: Equatable, Sendable {
		/// More would let a server fill the memory.
		private static let maximumTextLength = 1024 * 1024

		var protocolVersion: String
		/// The most bytes of a command with its end. The server disconnects who sends more.
		var commandLength: Int
		/// The most bytes of a text.
		var textLength: Int

		/// The most bytes of a message with attributes.
		var messageLength: Int { textLength + 64 * 1024 }

		init(_ string: String) {
			let values = Attributes(string.split(separator: " ").map(String.init))

			protocolVersion = (values["protocol"] ?? "1.2").printableLine
			commandLength = max(values.number("command") ?? 0, 256 * 1024)
			textLength = min(max(values.number("text") ?? 0, 64 * 1024), Self.maximumTextLength)
		}
	}

	/// How the offer and the answer begin. The mark of the draft is left out as soon as the protocol is final.
	private static let heading = ["x1", "draft=1"]

	/// What the client sends when it introduces itself.
	static let offer = (heading + Capability.allCases.map { "\($0.rawValue)=\($0.version)" }).joined(separator: " ")

	let capabilities: Set<Capability>
	var parameters: Parameters

	/// Reads the answer of a server. Returns `nil` if it follows another draft or framework, which this client must not use.
	init?(_ answer: String, parameters: String) {
		let items = answer.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
		let rest = items.dropFirst(Self.heading.count)

		guard items.starts(with: Self.heading), !rest.contains(where: \.isDraftMark) else { return nil }

		let versions = Attributes(rest)

		capabilities = Set(Capability.allCases.filter { capability in
			versions.number(capability.rawValue).map { (1...capability.version).contains($0) } ?? false
		})
		self.parameters = Parameters(parameters)
	}
}

private extension String {
	var isDraftMark: Bool {
		self == "draft" || utf8.starts(with: "draft=".utf8)
	}
}
