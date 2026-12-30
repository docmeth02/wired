import Foundation
import SQLite3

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

	/// The server may be running, or have crashed. Without its log, the database can be read without creating files beside it.
	static func counts(at path: String) -> Counts {
		guard Files.exists(path) else { return Counts() }

		let url = URL(filePath: path).absoluteString + (Files.exists(path + "-wal") ? "?mode=ro" : "?immutable=1")
		var database: OpaquePointer?

		defer { sqlite3_close_v2(database) }

		let isOpen = sqlite3_open_v2(url, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK

		sqlite3_busy_timeout(database, 1000)

		func count(_ rows: String) -> Int? {
			var statement: OpaquePointer?

			defer { sqlite3_finalize(statement) }

			guard isOpen, sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM \(rows)", -1, &statement, nil) == SQLITE_OK,
				sqlite3_step(statement) == SQLITE_ROW else { return nil }

			return Int(sqlite3_column_int64(statement, 0))
		}

		return Counts(
			boards: count("boards WHERE NOT deleted"),
			posts: count("posts WHERE NOT deleted"),
			// The topic is an entry as well.
			lines: count("entries WHERE type != 3 AND NOT deleted"),
			pictures: count("pictures WHERE stored AND NOT deleted"),
			bans: count("bans WHERE expires > strftime('%s', 'now')"))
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
}
