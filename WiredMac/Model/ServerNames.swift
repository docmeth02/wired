import Foundation

/// The names of a server. All places show the same one, which is `label`.
struct ServerNames: Equatable, Sendable {
	enum Kind: String, Codable, Sendable {
		case bookmark, server, address
	}

	/// The name of a server whose administrator has not chosen one. Many have it, so it tells nothing.
	private static let factoryName = "Wired Server"

	/// What the user calls the server, or empty.
	var bookmark: String
	/// What the server calls itself, or empty.
	var server: String
	var address: String
	/// What the user wants to see.
	var chosen: Kind?

	func name(_ kind: Kind) -> String {
		switch kind {
		case .bookmark: bookmark
		case .server: server
		case .address: address
		}
	}

	/// A name with what it is.
	func description(of kind: Kind) -> String {
		switch kind {
		case .bookmark: String(localized: "Bookmark Name: \(bookmark)")
		case .server: String(localized: "Server Name: \(server)")
		case .address: String(localized: "Address: \(address)")
		}
	}

	/// All names, one in each line.
	var description: String {
		[.bookmark, .server, .address].filter { !name($0).isEmpty }.map(description).joined(separator: "\n")
	}

	/// The names that differ and are not missing.
	var kinds: [Kind] {
		var names: Set<String> = [""]

		return [.bookmark, .server, .address].filter { names.insert(name($0)).inserted }
	}

	var label: String {
		if let chosen, !name(chosen).isEmpty { return name(chosen) }

		return bookmark.isEmpty ? automaticLabel : bookmark
	}

	/// The label without a name from the user.
	var automaticLabel: String {
		server.isEmpty || server == Self.factoryName ? address : server
	}

	/// The kind of name that is shown.
	var shown: Kind {
		kinds.first { name($0) == label } ?? .address
	}

	/// The kind that follows the one that is shown.
	var next: Kind {
		let kinds = kinds
		let index = kinds.firstIndex(of: shown) ?? 0

		return kinds[(index + 1) % kinds.count]
	}
}

/// How the sidebar shows a server.
struct ServerDisplay: Codable, Hashable, Sendable {
	/// The name that the user has chosen, or `nil` for the usual one.
	var name: ServerNames.Kind?
	var isCollapsed = false
}
