import Foundation

/// The paths that transfers use, so that no two of them use the same files.
///
/// All servers share those on this computer. Those on a server belong to its transfers.
@MainActor
final class ReservedPaths {
	private var paths: [Transfer.ID: String] = [:]
	private var reserved: Set<String> = []
	/// How many reserved paths are below a folder.
	private var counts: [String: Int] = [:]

	/// Reserves a file or folder on this computer. Most volumes don't distinguish upper and lower case.
	func reserve(_ url: URL, for transfer: Transfer) -> Bool {
		reserve(url.path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil), for: transfer)
	}

	/// Reserves a path instead of the last one, unless it is in use, contains something that is, or is in a folder that is.
	func reserve(_ path: String, for transfer: Transfer) -> Bool {
		let oldPath = paths[transfer.id]

		release(transfer)

		let isFree = counts[path] == nil && reserved.isDisjoint(with: RemotePath.ancestors(of: path))

		if let path = isFree ? path : oldPath {
			paths[transfer.id] = path
			reserved.insert(path)

			for folder in RemotePath.ancestors(of: path).dropLast() {
				counts[folder, default: 0] += 1
			}
		}

		return isFree
	}

	func release(_ transfer: Transfer) {
		guard let path = paths.removeValue(forKey: transfer.id) else { return }

		reserved.remove(path)

		for folder in RemotePath.ancestors(of: path).dropLast() {
			counts[folder] = counts[folder].flatMap { $0 > 1 ? $0 - 1 : nil }
		}
	}
}
