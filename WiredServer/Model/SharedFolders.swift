import Foundation
import WiredServerModel

/// Finds the folder that a restored server shares. Files that are there already are never replaced.
struct SharedFolders {
	/// That of this server.
	private let currentPath: String
	/// What is for something else, in the data folder or wherever this server has it.
	private let reservedPaths: [String]
	private let dataPath = Files.resolved(WCDataPath())

	init(server: ServerFiles, standard: WCConfig) {
		currentPath = server.paths["files"]!
		reservedPaths = ServerFiles.settingsOfPaths.filter { $0 != "files" }.flatMap { [Files.resolved(standard.path(forKey: $0)), server.paths[$0]!] }
			+ ["index", "banner"].compactMap(server.path(ofSetting:)) + [Files.resolved(WCExpandWiredPath("etc"))] + ServerFiles.otherPaths
	}

	/// The one of the settings if it can be used here, or the present one. Files of a backup only go to one that is free, or to a
	/// new one beside it.
	func path(for config: WCConfig, includesFiles: Bool) -> String {
		let path = Files.resolved(config.path(forKey: "files"))

		guard includesFiles else {
			return path == currentPath || isForDocuments(path) && Self.isFolder(path) ? path : currentPath
		}

		for path in [path, currentPath] where path == currentPath || isForDocuments(path) {
			let parent = (path as NSString).deletingLastPathComponent
			let isVolume = Self.isFolder(path) && Files.volume(of: path) != Files.volume(of: parent)

			// It may belong to a volume that is not connected.
			if WCInstaller.missingFolder(ofPath: path, outside: WCDataPath()) != nil { continue }

			if isVolume, access(path, W_OK) == 0 {
				return Files.freePath(path + "/" + Backup.Role.files.name)
			}

			if !isVolume, access(parent, W_OK) == 0 {
				return Self.isFree(path) ? path : Files.freePath(path + " " + FileExchange.dateName())
			}
		}

		return Files.freePath(dataPath + "/" + Backup.Role.files.name + " " + FileExchange.dateName())
	}

	/// The settings could name any folder. Those of the server itself, of the system and of programs must not be shared, and the
	/// system would run what lies in some of them.
	private func isForDocuments(_ path: String) -> Bool {
		if Files.isInside(dataPath, path) || reservedPaths.contains(where: { Self.belongs(path, to: $0) }) { return false }

		if path.hasPrefix(dataPath + "/") { return !Self.isHidden(path.dropFirst(dataPath.count)) }

		return [Files.resolved(NSHomeDirectory()), "/Users/Shared", "/Volumes"].contains { folder in
			let names = path.dropFirst(folder.count)

			return path.hasPrefix(folder + "/") && !Self.isHidden(names) && !names.split(separator: "/").contains { $0.lowercased() == "library" }
		}
	}

	private static func isHidden(_ path: Substring) -> Bool {
		path.split(separator: "/").contains { $0.hasPrefix(".") }
	}

	/// Whether it is this file or folder of the server, or in it, or around it, or something that was put aside beside it, whose name
	/// begins with the same: "pictures.old" or "pictures 2027-01-04 20.15.00.unused". Some letters are the same for the volume.
	private static func belongs(_ path: String, to reservedPath: String) -> Bool {
		if Files.isInside(path, reservedPath) || Files.isInside(reservedPath, path) { return true }

		let path = path.folding(options: .caseInsensitive, locale: nil), reservedPath = reservedPath.folding(options: .caseInsensitive, locale: nil)

		return reservedPath.hasPrefix(path + "/")
			|| path.hasPrefix(reservedPath) && path.dropFirst(reservedPath.count).prefixMatch(of: /$|[\/.\-]| \d/) != nil
	}

	private static func isFolder(_ path: String) -> Bool {
		var information = stat()

		return stat(path, &information) == 0 && information.st_mode & S_IFMT == S_IFDIR
	}

	/// Whether nothing is there, or only the empty folders of a new server, which have their types and marks in ".wired".
	static func isFree(_ path: String) -> Bool {
		guard Files.exists(path) else { return true }

		func names(in path: String) -> Set<String>? {
			(try? FileManager.default.contentsOfDirectory(atPath: path)).map { Set($0).subtracting([".DS_Store", ".localized"]) }
		}

		let folders = (names(in: WCInstaller.path(ofDefault: "files")) ?? []).union(["Attachments"])

		guard let found = names(in: path), found.isSubset(of: folders) else { return false }

		return found.allSatisfy { names(in: path + "/" + $0)?.isSubset(of: [".wired"]) == true }
	}
}
