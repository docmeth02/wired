import Foundation

/// Where the downloads of all servers write, so that no two of them use the same files.
@MainActor
final class ReservedPaths {
	private var paths: [Transfer.ID: String] = [:]

	/// Reserves a file or folder, unless it is in use, contains something that is, or is in a folder that is.
	func reserve(_ url: URL, for transfer: Transfer) -> Bool {
		let path = Self.key(for: url)
		let isFree = paths.allSatisfy { id, other in
			id == transfer.id || !(RemotePath.isEqual(path, orBelow: other) || RemotePath.isEqual(other, orBelow: path))
		}

		if isFree {
			paths[transfer.id] = path
		}

		return isFree
	}

	func release(_ transfer: Transfer) {
		paths[transfer.id] = nil
	}

	/// Most volumes don't distinguish upper and lower case.
	private static func key(for url: URL) -> String {
		url.path.precomposedStringWithCanonicalMapping.lowercased()
	}
}
