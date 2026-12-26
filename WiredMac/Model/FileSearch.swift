import Foundation
import Observation

/// The search for files on a server.
@MainActor @Observable
final class FileSearch {
	enum Kind: CaseIterable {
		case any, folder, document, audio, image, movie

		private static let audioExtensions: Set = ["aif", "aiff", "au", "flac", "m4a", "mid", "midi", "mp3", "mp4", "ogg", "wav"]
		private static let imageExtensions: Set = ["bmp", "eps", "gif", "heic", "ico", "jpeg", "jpg", "pct", "pict", "png", "psd", "sgi", "tga",
			"tif", "tiff", "webp"]
		private static let movieExtensions: Set = ["avi", "dv", "flash", "m4v", "mkv", "mov", "mp4", "mpeg", "mpg", "mpg4", "rm", "swf", "wvm"]

		func contains(_ file: RemoteFile) -> Bool {
			switch self {
			case .any: true
			case .folder: file.isFolder
			case .audio: Self.audioExtensions.contains(file.fileExtension)
			case .image: Self.imageExtensions.contains(file.fileExtension)
			case .movie: Self.movieExtensions.contains(file.fileExtension)
			case .document: !file.isFolder && ![Kind.audio, .image, .movie].contains { $0.contains(file) }
			}
		}
	}

	/// More results are not shown.
	private static let maximumResults = 10_000

	var text = ""

	var kind = Kind.any {
		didSet { selection.formIntersection(results.map(\.path)) }
	}

	private var allResults: [RemoteFile] = []
	/// Another one for the results of each search.
	private(set) var version: UUID?
	private(set) var isSearching = false
	/// What was searched last.
	private(set) var searchedText: String?

	var selection: Set<String> = [] {
		didSet { details.show(selectedFiles) }
	}

	let details: FileDetails

	@ObservationIgnored private weak var session: Session?
	@ObservationIgnored private var request: Task<Void, Never>?

	init(session: Session) {
		self.session = session
		details = FileDetails(session: session, isShown: false)
		details.select = { [weak self] in self?.selection = Set($0.map(\.path)) }
	}

	var results: [RemoteFile] {
		kind == .any ? allResults : allResults.filter(kind.contains)
	}

	/// Whether something was found, of any kind.
	var hasResults: Bool { !allResults.isEmpty }

	var selectedFiles: [RemoteFile] {
		selection.isEmpty ? [] : allResults.filter { selection.contains($0.path) }
	}

	/// Shows the new name of a file or folder.
	func follow(_ path: String, from oldPath: String) {
		guard allResults.contains(where: { RemotePath.isEqual($0.path, orBelow: oldPath) }) else { return }

		for index in allResults.indices {
			allResults[index].path = RemotePath.renamed(allResults[index].path, from: oldPath, to: path)
		}

		version = UUID()
		selection = Set(selection.map { RemotePath.renamed($0, from: oldPath, to: path) })
	}

	/// Only the results of the last search are shown.
	func start() {
		guard let session, session.isConnected, !text.isEmpty else { return }

		request?.cancel()
		isSearching = true
		request = Task { [text] in
			var files: [RemoteFile] = []
			var paths: Set<String> = []
			var failure: ServerError?

			do {
				try await session.perform([.search(text)]) { message in
					if case .foundFile(let file) = message, files.count < Self.maximumResults, paths.insert(file.path).inserted {
						files.append(file)
					}
				}
			} catch {
				failure = error as? ServerError
			}

			guard !Task.isCancelled else { return }

			isSearching = false

			if let failure {
				session.show(failure)
			} else if session.isConnected {
				allResults = files
				searchedText = text
				version = UUID()
				selection = []
			}
		}
	}
}
