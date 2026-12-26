import Foundation
import UniformTypeIdentifiers

/// How a list of files is sorted.
struct FileOrder: Codable, Equatable, Sendable {
	enum Column: String, Codable, CaseIterable, Sendable {
		case name, location, kind, created, modified, size
	}

	/// A file with the texts that are slow to make.
	private struct Entry {
		var file: RemoteFile
		var name: String
		var kind: String
	}

	var column = Column.name
	var isAscending = true

	/// Files that are equal otherwise follow their names, as in the Finder.
	func sort(_ files: [RemoteFile]) -> [RemoteFile] {
		let entries = files.map { Entry(file: $0, name: $0.name, kind: column == .kind ? $0.kindDescription : "") }

		return entries.sorted { (first: Entry, second: Entry) -> Bool in
			let result: ComparisonResult = switch column {
			case .name: .orderedSame
			case .location: RemotePath.parent(of: first.file.path).compareAsInFinder(RemotePath.parent(of: second.file.path))
			case .kind: first.kind.compareAsInFinder(second.kind)
			case .created: Self.compare(first.file.created ?? .distantPast, second.file.created ?? .distantPast)
			case .modified: Self.compare(first.file.modified ?? .distantPast, second.file.modified ?? .distantPast)
			// The number of items says nothing about the size of a folder.
			case .size: Self.compare(first.file.isFolder ? 0 : 1, second.file.isFolder ? 0 : 1).orElse(Self.compare(first.file.size, second.file.size))
			}

			return result.orElse(first.name.compareAsInFinder(second.name)) == (isAscending ? .orderedAscending : .orderedDescending)
		}.map(\.file)
	}

	private static func compare<Value: Comparable>(_ first: Value, _ second: Value) -> ComparisonResult {
		first == second ? .orderedSame : first < second ? .orderedAscending : .orderedDescending
	}
}

private extension ComparisonResult {
	func orElse(_ other: @autoclosure () -> ComparisonResult) -> ComparisonResult {
		self == .orderedSame ? other() : self
	}
}

private extension String {
	/// On macOS 14, `localizedStandardCompare` can answer the first question of a process wrongly.
	func compareAsInFinder(_ other: String) -> ComparisonResult {
		compare(other, options: [.caseInsensitive, .numeric, .widthInsensitive, .forcedOrdering], locale: .current)
	}
}

extension RemoteFile {
	var isFolder: Bool { kind != .file }

	/// The name as it can be shown.
	var name: String {
		RemotePath.name(of: path).printableLine
	}

	var fileExtension: String {
		(RemotePath.name(of: path) as NSString).pathExtension.lowercased()
	}

	/// "Folder" or "PNG image"
	var kindDescription: String {
		switch kind {
		case .folder: String(localized: "Folder")
		case .uploads: String(localized: "Uploads Folder")
		case .dropBox: String(localized: "Drop Box")
		case .file: UTType(filenameExtension: fileExtension, conformingTo: .data)?.localizedDescription ?? String(localized: "Document")
		}
	}

	/// "3 items" or "135 bytes"
	var sizeDescription: String {
		isFolder ? String(localized: "\(Int(clamping: size)) items") : size.byteDescription
	}
}

extension [RemoteFile] {
	/// "8 items, 135 bytes"
	var summary: String {
		[String(localized: "\(count) items"), sizeDescription].compactMap { $0 }.joinedPhrases
	}

	/// "135 bytes" for all files, or `nil` if there are only folders, whose size is not known.
	var sizeDescription: String? {
		let files = filter { !$0.isFolder }

		return files.isEmpty ? nil : files.reduce(UInt64(0)) { $0.addingReportingOverflow($1.size).partialValue }.byteDescription
	}
}

extension RemoteFile.Kind {
	/// What a folder with this name is probably for.
	init(forFolderNamed name: String) {
		if name.localizedCaseInsensitiveContains("upload") {
			self = .uploads
		} else if name.localizedCaseInsensitiveContains("drop box") {
			self = .dropBox
		} else {
			self = .folder
		}
	}
}
