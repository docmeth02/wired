import Foundation
import WiredServerModel

/// A backup of a server: a folder with its files, and a list of them. The format is described in docs/backup.md.
struct Backup: Codable {
	/// What a file is for the server. Each has its own name in the backup, whatever it is called on the server.
	enum Role: String, Codable, CaseIterable {
		case settings, users, groups, news, banlist, certificate, banner
		case database, pictures
		case originalNews, newsAuthors
		/// Those that the server shares.
		case files

		/// Without the suffix of a banner. Two of them are folders.
		var name: String {
			switch self {
			case .settings: "wired.conf"
			case .certificate: "certificate.pem"
			case .originalNews: "news.original"
			case .newsAuthors: "news.authors"
			default: rawValue
			}
		}

		var isFolder: Bool { self == .files || self == .pictures }
	}

	/// A folder has neither a size nor a checksum.
	struct File: Codable {
		let role: Role
		let path: String
		var size: UInt64?
		var sha256: String?
	}

	/// How much there is, or nothing for what can't be counted or didn't exist in this version.
	struct Counts: Codable, Equatable, Sendable {
		var accounts: Int?
		var groups: Int?
		var bans: Int?
		var boards: Int?
		var posts: Int?
		var pictures: Int?
	}

	static let pathExtension = "wiredbackup"
	static let listName = "Backup.plist"
	static let currentFormat = 1

	var format = Backup.currentFormat
	/// Of the server.
	let version: String
	var date = Date.now
	let name: String
	var databaseVersion: Int?
	let counts: Counts
	let files: [File]

	// MARK: - Paths

	/// XML can't have control characters, which names of files can.
	static func encoded(_ path: String) -> String {
		String(String.UnicodeScalarView(path.unicodeScalars.flatMap { scalar in
			scalar.value < 0x20 || scalar.value == 0x7F || scalar == "%" ? Array(String(format: "%%%02X", scalar.value).unicodeScalars) : [scalar]
		}))
	}

	/// `nil` if it leads out of the backup, or to nothing.
	static func decoded(_ path: String) -> String? {
		guard let path = path.removingPercentEncoding, !path.contains("\0"),
			path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !["", ".", ".."].contains($0) }) else { return nil }

		return path
	}

	/// With the suffix that it has on the server, unless that is an unusual one.
	static func nameOfBanner(at path: String) -> String {
		let suffix = (path as NSString).pathExtension

		return Role.banner.name + (suffix.wholeMatch(of: /[A-Za-z0-9]+/) == nil ? "" : "." + suffix)
	}

	// MARK: - Versions

	/// That of this server, such as 2.1.
	static func serverVersion() throws -> String {
		guard let match = WCServer.shared().version()?.firstMatch(of: /\d+(\.\d+)+/) else { throw WCLaunchAgent.shared().programError() }

		return String(match.output.0)
	}

	static func isNewer(_ version: String, than otherVersion: String) -> Bool {
		let numbers = version.split(separator: ".").map { Int($0) ?? .max }, others = otherVersion.split(separator: ".").map { Int($0) ?? 0 }
		let count = max(numbers.count, others.count)

		func padded(_ numbers: [Int]) -> [Int] { numbers + Array(repeating: 0, count: count - numbers.count) }

		return padded(others).lexicographicallyPrecedes(padded(numbers))
	}
}
