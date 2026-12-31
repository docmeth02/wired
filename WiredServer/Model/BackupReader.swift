import Foundation
import WiredServerModel

/// A backup that somebody has chosen. It may be damaged, or made to do harm, so nothing in it is used that is not in its list,
/// and as its list says.
struct BackupReader: Sendable {
	struct Entry: Sendable {
		let role: Backup.Role
		/// In the backup.
		let path: String
		/// `nil` for a folder.
		let contents: FileCopier.Contents?
	}

	/// Without links.
	let folder: String
	let date: Date
	let version: String
	let entries: [Entry]

	/// What all versions of the list have.
	private struct Header: Decodable {
		let format: Int
		let version: String?
	}

	init(_ url: URL) throws {
		guard let folder = try? Files.realPath(url.path), let data = try? Data(contentsOf: URL(filePath: folder + "/" + Backup.listName)),
			let header = try? PropertyListDecoder().decode(Header.self, from: data) else {
			throw WCErrorWithDescription(String(localized: "“\(url.lastPathComponent)” is not a backup of Wired Classic Server"), Self.nothingChanged)
		}

		guard try header.format <= Backup.currentFormat && !Backup.isNewer(header.version ?? "0", than: Backup.serverVersion()) else {
			throw WCErrorWithDescription(String(localized: "The backup is from a newer version of Wired Classic Server"),
				String(localized: "Update the application first. Nothing was changed."))
		}

		guard let backup = try? PropertyListDecoder().decode(Backup.self, from: data), let entries = Self.entries(of: backup) else {
			throw Self.damage(Backup.listName)
		}

		self.folder = folder
		date = backup.date
		version = backup.version
		self.entries = entries
	}

	/// Whether there is a list, whatever is missing.
	static func isBackup(_ path: String) -> Bool {
		(try? PropertyListDecoder().decode(Header.self, from: Data(contentsOf: URL(filePath: path + "/" + Backup.listName)))) != nil
	}

	private static var nothingChanged: String { String(localized: "Nothing was changed.") }

	static func damage(_ path: String) -> any Error {
		WCErrorWithDescription(String(localized: "The backup is damaged"),
			String(localized: "“\(path)” is not as it was when the backup was made. Nothing was changed. Choose another backup."))
	}

	/// `nil` if the list can't be from a backup.
	private static func entries(of backup: Backup) -> [Entry]? {
		var entries: [Entry] = [], paths: Set<String> = [], folders: Set<String> = [Backup.Role.pictures.name]

		for file in backup.files {
			guard let path = Backup.decoded(file.path), paths.insert(path).inserted, isPath(path, of: file.role),
				!path.contains("/") || folders.contains((path as NSString).deletingLastPathComponent) else { return nil }

			if let size = file.size, let checksum = file.sha256 {
				guard path != Backup.Role.files.name else { return nil }

				entries.append(Entry(role: file.role, path: path, contents: FileCopier.Contents(size: size, checksum: checksum)))
			} else {
				guard file.role == .files, file.size == nil, file.sha256 == nil else { return nil }

				folders.insert(path)
				entries.append(Entry(role: file.role, path: path, contents: nil))
			}
		}

		let roles = entries.map(\.role).filter { !$0.isFolder }

		// The sizes are added up later.
		guard Set(roles).count == roles.count, ServerBackup.necessaryRoles.allSatisfy(roles.contains),
			entries.reduce(0, { $0 + Double($1.contents?.size ?? 0) }) < 0x1p60 else { return nil }

		return entries
	}

	private static func isPath(_ path: String, of role: Backup.Role) -> Bool {
		switch role {
		case .files: path == role.name || path.hasPrefix(role.name + "/") && !path.split(separator: "/").contains { Files.isAttributes(String($0)) }
		case .pictures: path.hasPrefix(role.name + "/") && path.split(separator: "/").count == 2
		case .banner: path == Backup.nameOfBanner(at: path)
		default: path == role.name
		}
	}

	// MARK: - What is in it

	func entry(of role: Backup.Role) -> Entry? {
		entries.first { $0.role == role && $0.contents != nil }
	}

	var includesFiles: Bool { entries.contains { $0.role == .files } }

	/// In bytes.
	func size(ofFiles isFile: Bool) -> UInt64 {
		entries.reduce(0) { $0 + (($1.role == .files) == isFile ? $1.contents?.size ?? 0 : 0) }
	}

	/// Names can have changed when somebody copied the backup to another system: a letter with an accent is one character or two, and
	/// Windows doesn't allow every name.
	private func path(of entry: Entry) -> String {
		let path = folder + "/" + entry.path

		if Files.exists(path) { return path }

		let spellings = [entry.path, entry.path.precomposedStringWithCanonicalMapping, entry.path.decomposedStringWithCanonicalMapping]
		let names = spellings + spellings.map { $0.split(separator: "/").map(Self.nameInWindows).joined(separator: "/") }

		return names.map { folder + "/" + $0 }.first(where: Files.exists) ?? path
	}

	/// As the server stores it on Windows.
	private static func nameInWindows(_ name: Substring) -> String {
		var scalars = Array(name.unicodeScalars)

		func replace(_ index: Int) {
			scalars[index] = Unicode.Scalar(0xF000 + scalars[index].value)!
		}

		for index in scalars.indices where scalars[index].value < 0x20 || "<>:\"|?*\\".unicodeScalars.contains(scalars[index]) {
			replace(index)
		}

		if scalars.last == "." || scalars.last == " " { replace(scalars.count - 1) }

		// Those of devices, whatever comes after the first dot.
		if let device = String(String.UnicodeScalarView(scalars)).prefixMatch(of: /(?i)(con|prn|aux|nul|(com|lpt)[0-9¹²³]) *(\.|$)/) {
			replace(device.1.unicodeScalars.count - 1)
		}

		return String(String.UnicodeScalarView(scalars))
	}

	/// The shared files can be very many. What is in them is compared when they are copied, before anything is replaced.
	func check(_ copier: FileCopier) throws {
		for entry in entries {
			let path = path(of: entry)

			if entry.role == .files {
				guard let information = Files.information(at: path), information.kind == (entry.contents == nil ? .folder : .file),
					entry.contents.map({ $0.size == information.size }) ?? true, !Files.isAlias(path) else { throw Self.damage(entry.path) }
			} else {
				try compare(entry) { try copier.contents(of: path) }
			}
		}
	}

	func copy(_ entry: Entry, to newPath: String, _ copier: FileCopier) throws {
		try compare(entry) {
			try entry.role == .files ? copier.copyWithAttributes(path(of: entry), to: newPath) : copier.copyPrivately(path(of: entry), to: newPath)
		}

		// The server would share what it leads to. No checksum tells it.
		if Files.isAlias(newPath) { throw Self.damage(entry.path) }
	}

	/// Whoever has it can give another file at the next time, also if it was compared before: it may be on a server of somebody else.
	func data(of entry: Entry) throws -> Data {
		var data = Data()

		try compare(entry) {
			let file = try FileCopier(progress: Progress()).data(of: path(of: entry))

			data = file.data

			return file.contents
		}

		return data
	}

	/// What such a file says, or `nil` if there is none.
	func mark(at path: String) throws -> String? {
		try entries.first { $0.path == path && $0.contents != nil }.map { try ServerFiles.mark(in: data(of: $0)) }
	}

	/// All that are for a folder of the server.
	func copyFolder(_ role: Backup.Role, to newPath: String, _ copier: FileCopier) throws {
		let entries = entries.filter { $0.role == role && $0.path != role.name }

		func newPlace(_ entry: Entry) -> String { newPath + entry.path.dropFirst(role.name.count) }

		try role == .files ? Files.createFolder(newPath) : Files.createPrivateFolder(newPath)

		for entry in entries {
			if entry.contents == nil {
				try Files.createFolder(newPlace(entry))
			} else {
				try copy(entry, to: newPlace(entry), copier)
			}
		}

		for entry in entries.reversed() where entry.contents == nil {
			try copier.copyAttributes(ofFolder: path(of: entry), to: newPlace(entry))
		}
	}

	private func compare(_ entry: Entry, _ read: () throws -> FileCopier.Contents) throws {
		do {
			guard try read() == entry.contents else { throw Self.damage(entry.path) }
		} catch FileError.unreadable(path(of: entry), _) {
			throw Self.damage(entry.path)
		}
	}
}
