/// Paths on a server, which begin with a slash.
enum RemotePath {
	static let root = "/"
	/// Longer ones can't exist.
	static let maximumLength = 4096

	static func name(of path: String) -> String {
		path.split(separator: "/").last.map(String.init) ?? root
	}

	static func parent(of path: String) -> String {
		guard let slash = path.lastIndex(of: "/"), slash > path.startIndex else { return root }

		return String(path[..<slash])
	}

	static func isValidName(_ name: String) -> Bool {
		!["", ".", ".."].contains(name) && !name.contains("/")
	}

	static func child(_ name: String, of folder: String) -> String {
		folder == root ? root + name : "\(folder)/\(name)"
	}

	/// The names below a folder, or `nil` if the path is somewhere else.
	static func names(of path: String, below folder: String) -> [String]? {
		let prefix = folder.hasSuffix("/") ? folder : folder + "/"

		guard path.hasPrefix(prefix) else { return nil }

		return path.dropFirst(prefix.count).split(separator: "/").map(String.init)
	}

	static func isEqual(_ path: String, orBelow folder: String) -> Bool {
		path == folder || names(of: path, below: folder) != nil
	}

	/// The root and all folders on the way to a path, which is the last one.
	static func ancestors(of path: String) -> [String] {
		path.split(separator: "/").reduce(into: [root]) { result, name in
			result.append(child(String(name), of: result.last ?? root))
		}
	}
}
