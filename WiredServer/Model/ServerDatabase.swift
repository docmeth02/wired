import Foundation
import SQLite3
import WiredServerModel

/// The database of the server, which only reads and writes it with SQLite as well.
enum ServerDatabase {
	/// How much there is of what people see, or `nil` for what can't be counted.
	struct Counts {
		var boards: Int? = 0
		var posts: Int? = 0
		var lines: Int? = 0
		var pictures: Int? = 0
		var bans: Int? = 0
	}

	/// A database is one file, with others beside it while it is used or after a crash.
	static let suffixes = ["", "-wal", "-shm", "-journal"]

	static func counts(at path: String) -> Counts {
		guard Files.exists(path) else { return Counts() }

		return read(path) { value in
			func count(_ rows: String) -> Int? { value("SELECT COUNT(*) FROM \(rows)").flatMap { Int($0) } }

			return Counts(
				boards: count("boards WHERE NOT deleted"),
				posts: count("posts WHERE NOT deleted"),
				// The topic is an entry as well.
				lines: count("entries WHERE type != 3 AND NOT deleted"),
				pictures: count("pictures WHERE stored AND NOT deleted"),
				bans: count("bans WHERE expires > strftime('%s', 'now')"))
		}
	}

	/// That of its tables.
	static func version(at path: String) -> Int? {
		read(path) { $0("PRAGMA user_version").flatMap { Int($0) } }
	}

	/// Whether the server has created its tables.
	static func isComplete(at path: String) -> Bool {
		read(path) { $0("SELECT identifier FROM store") } != nil
	}

	/// By which the server knows its folders for pictures again. A database that has never had one has none.
	static func markOfPictures(at path: String) -> String? {
		read(path) { $0("SELECT pictures FROM store") }
	}

	/// The server may be running, or have crashed. Without its log, the database can be read without creating files beside it.
	private static func read<Value>(_ path: String, _ body: ((_ statement: String) -> String?) -> Value) -> Value {
		let url = URL(filePath: path).absoluteString + (Files.exists(path + "-wal") ? "?mode=ro" : "?immutable=1")
		var database: OpaquePointer?

		defer { sqlite3_close_v2(database) }

		let isOpen = sqlite3_open_v2(url, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK

		sqlite3_busy_timeout(database, 1000)

		return body { statement in
			var prepared: OpaquePointer?

			defer { sqlite3_finalize(prepared) }

			guard isOpen, sqlite3_prepare_v2(database, statement, -1, &prepared, nil) == SQLITE_OK, sqlite3_step(prepared) == SQLITE_ROW else { return nil }

			return sqlite3_column_text(prepared, 0).map { String(cString: $0) }
		}
	}

	/// Whether something else uses it. If a server has crashed, this also completes it with what is still in its log. It only
	/// reads otherwise, as SQLite would write into a file that is no database.
	static func isInUse(at path: String) -> Bool {
		var database: OpaquePointer?

		defer { sqlite3_close_v2(database) }

		guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return false }

		// Whatever else is wrong with it, it can be moved.
		return [SQLITE_BUSY, SQLITE_LOCKED].contains(sqlite3_exec(database,
			"PRAGMA locking_mode = EXCLUSIVE; SELECT COUNT(*) FROM sqlite_master; PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil))
	}

	// MARK: - Copies

	/// Also while the server uses it. The copy is one state of it, and is checked.
	static func copy(_ path: String, to newPath: String) throws {
		try run("backup-database", newPath, on: path)
	}

	/// Clients forget what they know about the one that was copied, which may have gone on since.
	static func prepareForUse(at path: String) throws {
		try run("restore-database", on: path)
	}

	/// The settings of the server may be wrong or belong to another one, so the command gets its own.
	private static func run(_ arguments: String..., on path: String) throws {
		let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
		let settings = folder.appending(path: "wired.conf").path
		var status: Int32 = -1

		defer { try? FileManager.default.removeItem(at: folder) }

		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
		try "database = \(path)\n".write(toFile: settings, atomically: false, encoding: .utf8)

		guard let output = WCServer.shared().output(withArguments: ["-d", folder.path, "-f", settings] + arguments, status: &status) else {
			throw WCLaunchAgent.shared().programError()
		}

		if status != 0 {
			throw WCErrorWithDescription(String(localized: "The database can’t be used"), output.trimmingCharacters(in: .whitespacesAndNewlines))
		}
	}
}
