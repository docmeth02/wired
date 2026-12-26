import Foundation
import Observation

/// The files of a server, as the user browses them.
@MainActor @Observable
final class Files {
	/// What is in a folder.
	struct Listing {
		fileprivate(set) var files: [RemoteFile] = []
		/// The free space, if the user may upload and the server tells it.
		fileprivate(set) var available: UInt64?
		fileprivate(set) var isLoading = false
		/// Another one for the files of each folder and server, and whenever they change. `nil` before they are loaded.
		fileprivate(set) var version: UUID?
	}

	/// More files of a folder are not shown.
	private static let maximumFiles = 50_000
	/// The folders whose files are kept.
	private static let maximumListings = 50

	/// The folder that is shown. In columns, it is the last one.
	private(set) var folder = RemotePath.root
	private(set) var listings: [String: Listing] = [:]
	private var history = [RemotePath.root]
	private var position = 0

	/// The paths of the selected files, which are in the same folder.
	var selection: Set<String> = [] {
		didSet { updateDetails() }
	}

	/// The folder whose list has got the keys, or gets them next.
	var focusedColumn: String?

	let details: FileDetails

	@ObservationIgnored private weak var session: Session?
	/// What gets selected as soon as it is in its list.
	@ObservationIgnored private var pendingSelection: String?
	@ObservationIgnored private var requests: [String: Task<Void, Never>] = [:]

	init(session: Session) {
		self.session = session
		details = FileDetails(session: session, isShown: true)
		details.select = { [weak self] in self?.show($0) }
	}

	var listing: Listing {
		listings[folder] ?? Listing()
	}

	/// The folders of all columns.
	var columns: [String] {
		RemotePath.ancestors(of: folder)
	}

	/// The selected files, in no particular order. A selection in a folder that is not shown doesn't count.
	var selectedFiles: [RemoteFile] {
		guard let path = selection.first, isShown(RemotePath.parent(of: path)) else { return [] }

		return listings[RemotePath.parent(of: path)]?.files.filter { selection.contains($0.path) } ?? []
	}

	private func isShown(_ folder: String) -> Bool {
		settings?.filesStyle == .columns ? columns.contains(folder) : folder == self.folder
	}

	/// The list shows less than the columns.
	func styleChanged() {
		if let path = selection.first, !isShown(RemotePath.parent(of: path)) {
			selection = []
		}
	}

	/// What kind of folder this is. For one that was not found in a list, the server decides what is possible.
	func kind(of folder: String) -> RemoteFile.Kind {
		listings[RemotePath.parent(of: folder)]?.files.first { $0.path == folder }?.kind ?? .folder
	}

	private func updateDetails() {
		details.show(selectedFiles)
	}

	// MARK: - Browsing

	var canGoBack: Bool { position > 0 }

	var canGoForward: Bool { position + 1 < history.count }

	/// Shows a folder, if necessary with one of its files selected.
	func open(_ folder: String, selecting path: String? = nil) {
		if folder != self.folder {
			history.removeSubrange((position + 1)...)
			history.append(folder)
			position += 1
		}

		show(folder, selecting: path)
	}

	func goBack() {
		guard canGoBack else { return }

		let previous = folder

		position -= 1
		show(history[position], selecting: RemotePath.parent(of: previous) == history[position] ? previous : nil)
	}

	func goForward() {
		guard canGoForward else { return }

		position += 1
		show(history[position])
	}

	/// Opens the folder that contains this one.
	func goUp() {
		if folder != RemotePath.root {
			open(RemotePath.parent(of: folder), selecting: folder)
		}
	}

	private func show(_ folder: String, selecting path: String? = nil) {
		self.folder = folder
		pendingSelection = nil
		selection = path.map { [$0] } ?? []
		load(folder)
	}

	/// Selects files in their folder.
	private func show(_ files: [RemoteFile]) {
		guard let folder = files.first.map({ RemotePath.parent(of: $0.path) }) else { return }

		if folder != self.folder {
			open(folder)
		}

		selection = Set(files.map(\.path))
	}

	/// Selects files like a click on them.
	func select(_ files: [RemoteFile]) {
		if settings?.filesStyle == .columns, let first = files.first {
			select(Set(files.map(\.path)), inColumn: RemotePath.parent(of: first.path))
		} else {
			show(files)
		}
	}

	/// Selects files in a column, which opens a single folder in the next one.
	func select(_ paths: Set<String>, inColumn column: String) {
		let selected = listings[column]?.files.filter { paths.contains($0.path) } ?? []

		if selected.count == 1, let file = selected.first, file.isFolder {
			open(file.path)
			selection = [file.path]
		} else {
			if folder != column {
				open(column)
			}

			selection = paths
		}
	}

	/// Moves the keys to the next or previous column.
	func moveFocus(from column: String, forward: Bool) {
		let columns = columns

		guard let index = columns.firstIndex(of: column), columns.indices.contains(forward ? index + 1 : index - 1) else { return }

		let target = columns[forward ? index + 1 : index - 1]

		if forward, let first = settings.map({ $0.fileOrder.sort(listings[target]?.files ?? []) })?.first {
			select([first.path], inColumn: target)
		} else if !forward {
			select([column], inColumn: target)
		}

		focusedColumn = target
	}

	private var settings: Settings? { session?.settings }

	// MARK: - Loading

	/// Loads what is shown for the first time.
	func loadIfNeeded() {
		for folder in columns where listings[folder] == nil {
			load(folder)
		}
	}

	func reload() {
		columns.forEach(load)
	}

	/// The files may have changed while there was no connection.
	func connectionBegan() {
		guard !listings.isEmpty else { return }

		listings = listings.filter { columns.contains($0.key) }
		reload()
	}

	/// Loads a folder again if it is shown, or forgets its files.
	func reload(_ folder: String) {
		if columns.contains(folder) {
			load(folder)
		} else {
			listings[folder] = nil
		}
	}

	/// The files that are already known stay until the new list is complete.
	private func load(_ folder: String) {
		guard let session, session.isConnected else { return }

		requests[folder]?.cancel()
		listings[folder, default: Listing()].isLoading = true
		requests[folder] = Task {
			var files: [String: RemoteFile] = [:]
			var available: UInt64?
			var failure: (any Error)?

			do {
				try await session.perform([.list(path: folder)]) { message in
					switch message {
					case .file(let file) where RemotePath.parent(of: file.path) == folder && files.count < Self.maximumFiles:
						files[file.path] = file
					case .filesCompleted(folder, let space):
						available = space
					default:
						break
					}
				}
			} catch {
				failure = error
			}

			guard !Task.isCancelled else { return }

			requests[folder] = nil
			finishLoading(folder, files: failure == nil ? Array(files.values) : nil, available: available)

			if let error = failure as? ServerError {
				session.show(error)
			}
		}
	}

	private func finishLoading(_ folder: String, files: [RemoteFile]?, available: UInt64?) {
		guard var listing = listings[folder] else { return }

		listing.isLoading = false

		if let files {
			listing.files = files
			listing.available = available == 0 ? nil : available
			listing.version = UUID()
		}

		listings[folder] = listing

		if files != nil, let path = pendingSelection, RemotePath.parent(of: path) == folder {
			pendingSelection = nil

			if isShown(folder) {
				selection = [path]
			}
		}

		// What is gone or never came can't be selected.
		if let path = selection.first, RemotePath.parent(of: path) == folder {
			let existing = Set(listing.files.map(\.path))

			if selection.isDisjoint(with: existing) {
				details.edit = FileDetails.Edit()
			}

			selection.formIntersection(existing)
		}

		updateDetails()
		removeOldListings()
	}

	private func removeOldListings() {
		guard listings.count > Self.maximumListings else { return }

		let shown = Set(columns)

		listings = listings.filter { shown.contains($0.key) || $0.value.isLoading }
	}

	func connectionEnded() {
		requests.values.forEach { $0.cancel() }
		requests = [:]

		for folder in listings.keys {
			listings[folder]?.isLoading = false
		}
	}

	// MARK: - Changes

	/// Whether the user may put files into a folder.
	func canUpload(to kind: RemoteFile.Kind) -> Bool {
		guard let session, session.isConnected else { return false }

		return kind == .uploads || kind == .dropBox ? session.privileges.upload : session.privileges.uploadAnywhere
	}

	/// The server doesn't create folders in a drop box for those who can't look into it.
	func canCreateFolders(in kind: RemoteFile.Kind) -> Bool {
		guard let session, session.isConnected else { return false }

		return switch kind {
		case .dropBox: session.privileges.upload && session.privileges.viewDropBoxes
		case .uploads: session.privileges.upload
		case .folder, .file: session.privileges.uploadAnywhere || session.privileges.createFolders
		}
	}

	/// Creates a folder in another one.
	func createFolder(_ name: String, kind: RemoteFile.Kind, in folder: String) {
		let path = RemotePath.child(name, of: folder)
		var commands = [Command.createFolder(path: path)]

		if kind != .folder {
			commands.append(.setKind(kind, path: path))
		}

		change(commands, stopsAtError: true, in: [folder], selecting: path)
	}

	/// Deletes what the user has agreed to. What is gone or was replaced since the question stays.
	func delete(_ files: [RemoteFile]) {
		let folders = Set(files.map { RemotePath.parent(of: $0.path) })

		Task {
			// Lists that are loading may already have something else.
			for folder in folders {
				while let request = requests[folder] {
					await request.value
				}
			}

			delete(unchanged(files), in: folders)
		}
	}

	private func delete(_ files: [RemoteFile], in folders: Set<String>) {
		if let file = files.first(where: { RemotePath.isEqual(folder, orBelow: $0.path) }) {
			open(RemotePath.parent(of: file.path))
		}

		change(files.map { .delete(path: $0.path) }, in: folders)
	}

	/// Those that are still the same, or in a folder whose list is not known.
	private func unchanged(_ files: [RemoteFile]) -> [RemoteFile] {
		let folders = Set(files.map { RemotePath.parent(of: $0.path) })
		let current = folders.reduce(into: [:]) { result, folder in
			listings[folder]?.files.forEach { result[$0.path] = $0 }
		}

		return files.filter { file in
			guard listings[RemotePath.parent(of: file.path)] != nil else { return true }

			return current[file.path].map { $0.isFolder == file.isFolder && $0.created == file.created } ?? false
		}
	}

	/// Whether files can be moved to a folder.
	func canMove(_ paths: [String], to folder: String) -> Bool {
		session?.isConnected == true && session?.privileges.alterFiles == true && paths.contains { RemotePath.parent(of: $0) != folder }
			&& !paths.contains { RemotePath.isEqual(folder, orBelow: $0) }
	}

	func move(_ paths: [String], to folder: String) {
		let paths = paths.filter { RemotePath.parent(of: $0) != folder }

		change(paths.map { .move(from: $0, to: RemotePath.child(RemotePath.name(of: $0), of: folder)) },
			in: Set(paths.map { RemotePath.parent(of: $0) } + [folder]))
	}

	/// Saves what the user has changed in the details.
	func save(_ unsaved: FileDetails.Unsaved) {
		let edit = unsaved.edit

		if let info = unsaved.info {
			change(info, name: edit.name ?? info.file.name, kind: edit.kind ?? info.file.kind, comment: edit.comment ?? info.comment, unsaved: unsaved)
		} else if let kind = edit.kind {
			setKind(kind, of: unsaved.files, unsaved: unsaved)
		}
	}

	/// Changes what is different from the known details of a file.
	func change(_ info: FileDetails.Info, name: String, kind: RemoteFile.Kind, comment: String, unsaved: FileDetails.Unsaved? = nil) {
		let path = info.file.path
		let folder = RemotePath.parent(of: path)
		let newPath = name == info.file.name ? path : RemotePath.child(name, of: folder)
		var commands: [Command] = []

		if kind != info.file.kind {
			commands.append(.setKind(kind, path: path))
		}

		if comment != info.comment {
			commands.append(.setComment(comment, path: path))
		}

		// The server takes the type and the comment along.
		if newPath != path {
			commands.append(.move(from: path, to: newPath))
		}

		// The user may have selected something else since.
		change(commands, stopsAtError: true, in: [folder], selecting: selection == [path] ? newPath : nil,
			renaming: newPath == path ? nil : (path, newPath), unsaved: unsaved)
	}

	private func setKind(_ kind: RemoteFile.Kind, of files: [RemoteFile], unsaved: FileDetails.Unsaved) {
		let changed = files.filter { $0.isFolder && $0.kind != kind }

		change(changed.map { .setKind(kind, path: $0.path) }, in: Set(changed.map { RemotePath.parent(of: $0.path) }), unsaved: unsaved)
	}

	/// Sends commands and shows what the server has made of them. `stopsAtError` is for those that depend on each other.
	/// The changes in the details stay there until they are really saved.
	private func change(_ commands: [Command], stopsAtError: Bool = false, in folders: Set<String>, selecting path: String? = nil,
		renaming: (from: String, to: String)? = nil, unsaved: FileDetails.Unsaved? = nil) {
		guard let session, session.isConnected else { return }

		guard !commands.isEmpty else {
			unsaved.map { $0.details.finish($0.edit) }

			return
		}

		Task {
			do {
				for step in stopsAtError ? commands.map({ [$0] }) : [commands] {
					try await session.perform(step)
				}

				unsaved.map { $0.details.finish($0.edit) }
				pendingSelection = path.flatMap { columns.contains(RemotePath.parent(of: $0)) ? $0 : nil }

				if let renaming {
					follow(renaming.to, from: renaming.from)
					session.search.follow(renaming.to, from: renaming.from)
				}
			} catch let error as ServerError {
				session.show(error)
			} catch {
				// The connection was lost, which the user can see.
				return
			}

			folders.forEach(reload)
			details.reload()
			session.search.details.reload()
		}
	}

	/// Stays in a folder that has got another name.
	private func follow(_ path: String, from oldPath: String) {
		let newFolder = RemotePath.renamed(folder, from: oldPath, to: path)

		history = history.map { RemotePath.renamed($0, from: oldPath, to: path) }

		if newFolder != folder {
			folder = newFolder
			load(folder)
		}
	}
}
