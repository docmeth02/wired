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
			+ ["etc", FileExchange.folderName].map { [dataPath] in dataPath + "/" + $0 }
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
		if Files.isInside(dataPath, path) { return false }

		let lowercasedPath = path.lowercased() + "/"

		if reservedPaths.map({ $0.lowercased() + "/" }).contains(where: { $0.hasPrefix(lowercasedPath) || lowercasedPath.hasPrefix($0) }) { return false }

		return path.hasPrefix(dataPath + "/") || [Files.resolved(NSHomeDirectory()), "/Users/Shared", "/Volumes"].contains { folder in
			path.hasPrefix(folder + "/")
				&& !path.dropFirst(folder.count + 1).split(separator: "/").contains { $0.hasPrefix(".") || $0.lowercased() == "library" }
		}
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
