import Foundation
import WiredServerModel

/// The accounts and groups in a backup, in a file that is only read line by line here, as the application may not understand it.
enum BackupAccounts {
	/// The folder of an account must not lead out of the shared files. The server takes care of it as well.
	static func confine(at path: String, isGroup: Bool) throws {
		let url = URL(filePath: path), index = isGroup ? 24 : 26
		let lines = try Data(contentsOf: url).split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
		var isChanged = false

		let newLines = lines.map { line in
			var fields = line.split(separator: UInt8(ascii: ":"), omittingEmptySubsequences: false)

			guard line.first != UInt8(ascii: "#"), fields.count > index, let folder = folder(fields[index]) else { return line }

			isChanged = true
			fields[index] = folder

			return Data(fields.joined(separator: [UInt8(ascii: ":")]))
		}

		if isChanged {
			try Data(newLines.joined(separator: [UInt8(ascii: "\n")])).write(to: url)
		}
	}

	/// `nil` if it can stay. What the server reads ends at a zero.
	private static func folder(_ folder: Data) -> Data? {
		var names: [Data] = []
		let path = folder.prefix { $0 != 0 }, parts = path.split(separator: UInt8(ascii: "/"))

		guard path.count < folder.count || parts.contains(Data("..".utf8)) else { return nil }

		for part in parts where part != Data(".".utf8) {
			if part != Data("..".utf8) {
				names.append(part)
			} else if !names.isEmpty {
				names.removeLast()
			}
		}

		return Data(names.flatMap { Data("/".utf8) + $0 })
	}
}
