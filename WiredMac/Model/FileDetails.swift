import Foundation
import Observation

/// The details of the selected files.
@MainActor @Observable
final class FileDetails {
	/// What only the server can tell about a file.
	struct Info: Hashable {
		var file: RemoteFile
		var checksum: String
		var comment: String
	}

	/// The selection changes quickly while the user moves through a list with the keys.
	private static let delay = Duration.milliseconds(200)

	var isShown: Bool
	private(set) var files: [RemoteFile] = []
	/// The details of a single file, when they have come.
	private(set) var info: Info?

	@ObservationIgnored private weak var session: Session?
	@ObservationIgnored private var request: Task<Void, Never>?

	init(session: Session, isShown: Bool) {
		self.isShown = isShown
		self.session = session
	}

	func show(_ files: [RemoteFile]) {
		guard files != self.files else { return }

		self.files = files
		load(after: Self.delay)
	}

	/// Asks the server again, after a change.
	func reload() {
		load(after: .zero)
	}

	private func load(after delay: Duration) {
		request?.cancel()

		if info?.file.path != files.first?.path || files.count != 1 {
			info = nil
		}

		guard files.count == 1, let path = files.first?.path else { return }

		request = Task {
			var result: Info?

			try? await Task.sleep(for: delay)

			guard !Task.isCancelled, let session else { return }

			// The list still shows a file that is gone or can't be read; that is no reason for an alert.
			try? await session.perform([.stat(path: path)]) { message in
				if case .fileInfo(let file, let checksum, let comment) = message, file.path == path {
					result = Info(file: file, checksum: checksum, comment: comment)
				}
			}

			if !Task.isCancelled {
				info = result
			}
		}
	}
}
