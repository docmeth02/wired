import Foundation
import WiredServerModel

/// The settings in a backup. The server only gets what the application has understood, in lines that it writes anew: otherwise
/// a line that both read differently could hide a setting from the checks of a restore.
struct BackupSettings: Sendable {
	private let text: String
	/// Of the file in the backup, in bytes.
	let size: Int

	init(_ data: Data) throws {
		if let number = Self.lineWithControlCharacter(in: data) {
			throw WCErrorWithDescription(String(localized: "The settings in the backup can’t be used"),
				String(localized: "Line \(number.formatted()) has a control character. Nothing was changed."))
		}

		let knownKeys = try Self.knownKeys()

		size = data.count
		text = Self.lines(of: data).map { line in
			if Self.isComment(line) {
				return String(String.UnicodeScalarView(line.unicodeScalars.filter { !Self.isControlCharacter($0) }))
			}

			// The server refuses a line that is no setting, and tells which one.
			guard let key = WCConfig.key(ofLine: line) else { return line }

			// It ignores a setting that it doesn't know, which can be from another version.
			return knownKeys.contains(key) ? "\(key) = \(WCConfig.value(ofLine: line)!)" : "# " + line
		}.joined(separator: "\n") + "\n"
	}

	/// Writes them into a new file.
	func createConfig(at path: String) throws -> WCConfig {
		guard FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
			throw FileError.unwritable(path, errno)
		}

		return try WCConfig(contentsOfFile: path)
	}

	/// The number of the first one that a restore would refuse, or `nil`. In a comment, they do no harm.
	static func lineWithControlCharacter(in data: Data) -> Int? {
		lines(of: data).firstIndex { !isComment($0) && $0.unicodeScalars.contains(where: isControlCharacter) }.map { $0 + 1 }
	}

	/// Without the end of a line in Windows. A line break is a single character with it, so characters are of no use here.
	private static func lines(of data: Data) -> [String] {
		var lines = ServerFiles.text(of: data).unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { line in
			String(String.UnicodeScalarView(line.last == "\r" ? line.dropLast() : line))
		}

		if lines.last?.isEmpty == true { lines.removeLast() }

		return lines
	}

	private static func isControlCharacter(_ scalar: Unicode.Scalar) -> Bool {
		scalar.value < 0x20 && scalar != "\t" || scalar.value == 0x7F
	}

	/// Or an empty one.
	private static func isComment(_ line: String) -> Bool {
		let first = line.unicodeScalars.first { $0 != " " && $0 != "\t" }

		return first == nil || first == "#"
	}

	/// All that the server has. The file of a new one has an example for each that is not set there.
	static func knownKeys() throws -> Set<String> {
		let config = try WCConfig(contentsOfFile: WCInstaller.path(ofDefault: ServerFiles.configFile))
		let examples = (config.lines() as! [String]).filter { $0.hasPrefix("#") && !$0.hasPrefix("# ") }

		return Set(config.keys() as! [String]).union(examples.compactMap { WCConfig.key(ofLine: String($0.dropFirst())) })
	}
}
