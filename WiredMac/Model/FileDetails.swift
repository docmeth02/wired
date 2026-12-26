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

	/// What the user has changed. What is `nil` stays as it is.
	struct Edit: Equatable {
		var name: String?
		var kind: RemoteFile.Kind?
		var comment: String?
	}

	/// Changes that were not saved when the user selected something else.
	struct Unsaved {
		let details: FileDetails
		let files: [RemoteFile]
		let info: Info?
		let edit: Edit

		var canBeSaved: Bool {
			edit.name.map(RemotePath.isValidName) ?? true
		}
	}

	/// The selection changes quickly while the user moves through a list with the keys.
	private static let delay = Duration.milliseconds(200)

	var isShown: Bool
	private(set) var files: [RemoteFile] = []
	/// The details of a single file, when they have come.
	private(set) var info: Info?

	/// What is changed but not saved. It stays while another page is shown.
	var edit = Edit()

	/// Selects files again.
	@ObservationIgnored var select: ([RemoteFile]) -> Void = { _ in }

	@ObservationIgnored private weak var session: Session?
	@ObservationIgnored private var request: Task<Void, Never>?

	init(session: Session, isShown: Bool) {
		self.isShown = isShown
		self.session = session
	}

	var hasChanges: Bool {
		edit != Edit()
	}

	/// The changes of what is shown now.
	var unsaved: Unsaved {
		Unsaved(details: self, files: files, info: info, edit: edit)
	}

	func show(_ files: [RemoteFile]) {
		guard files != self.files else { return }

		if hasChanges, Set(files.map(\.path)) != Set(self.files.map(\.path)) {
			let unsaved = unsaved

			edit = Edit()
			session?.askToSave(unsaved)
		}

		self.files = files
		load(after: Self.delay)
	}

	/// Goes back to files, to go on with their changes.
	func resume(_ unsaved: Unsaved) {
		select(unsaved.files)

		if Set(files.map(\.path)) == Set(unsaved.files.map(\.path)) {
			edit = unsaved.edit
			// They are needed to save the changes, even before the server has sent them again.
			info = unsaved.info
		}
	}

	/// Forgets changes that were saved, unless the user has gone on meanwhile.
	func finish(_ edit: Edit) {
		if self.edit == edit {
			self.edit = Edit()
		}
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
