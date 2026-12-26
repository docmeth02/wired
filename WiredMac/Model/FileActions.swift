import AppKit
import UniformTypeIdentifiers

/// What the user can do with files, for buttons, menus and dragging.
@MainActor
struct FileActions {
	struct Item: Identifiable {
		var title: String
		var isEnabled = true
		var perform: () -> Void

		var id: String { title }
	}

	let model: AppModel
	let session: Session

	private var files: Files { session.files }

	private var privileges: Privileges { session.privileges }

	// MARK: - Actions

	func canDownload(_ files: [RemoteFile]) -> Bool {
		session.isConnected && privileges.download && !files.isEmpty
	}

	func download(_ files: [RemoteFile]) {
		guard canDownload(files) else { return }

		files.forEach { session.transfers.download($0) }
	}

	func canOpen(_ files: [RemoteFile]) -> Bool {
		files.count == 1 && (files[0].isFolder || canDownload(files))
	}

	/// Opens a folder, or downloads a file.
	func open(_ file: RemoteFile) {
		if file.isFolder {
			model.show(.files, of: session)
			files.open(file.path)
		} else {
			download([file])
		}
	}

	func canPreview(_ files: [RemoteFile]) -> Bool {
		files.count == 1 && canDownload(files) && PreviewKind(files[0]) != nil
	}

	func preview(_ files: [RemoteFile]) {
		if canPreview(files) {
			session.transfers.preview(files[0])
		}
	}

	func canDelete(_ files: [RemoteFile]) -> Bool {
		session.isConnected && privileges.deleteFiles && !files.isEmpty
	}

	/// Asks before the files are deleted.
	func delete(_ files: [RemoteFile]) {
		if canDelete(files) {
			model.question = .delete(files, session)
		}
	}

	func copyNames(of files: [RemoteFile]) {
		NSPasteboard.general.clearContents()
		NSPasteboard.general.setString(files.map(\.name).joined(separator: "\n"), forType: .string)
	}

	/// Shows a file in the folder that contains it.
	func showInFiles(_ path: String) {
		model.show(.files, of: session)
		files.open(RemotePath.parent(of: path), selecting: path)
	}

	/// Selects the files, which are perhaps only clicked, because the details are those of the selection.
	private func showInfo(of files: [RemoteFile], isSearch: Bool) {
		let details = isSearch ? session.search.details : self.files.details

		if Set(details.files.map(\.path)) != Set(files.map(\.path)) {
			if isSearch {
				session.search.selection = Set(files.map(\.path))
			} else {
				self.files.select(files)
			}
		}

		details.isShown = true
	}

	/// The menu of files in a folder, or of the results of a search. Without files, it is that of the folder.
	func menu(for files: [RemoteFile], isSearch: Bool) -> [[Item]] {
		guard !files.isEmpty else {
			return isSearch ? [] : [
				[Item(title: String(localized: "New Folder…"), isEnabled: canCreateFolder) { model.sheet = .newFolder(session, folder: session.files.folder) },
					Item(title: String(localized: "Upload…"), isEnabled: canUpload, perform: chooseUploads)],
				[Item(title: String(localized: "Reload"), isEnabled: session.isConnected, perform: self.files.reload)],
			]
		}

		var items = [[
			Item(title: String(localized: "Download"), isEnabled: canDownload(files)) { download(files) },
			Item(title: String(localized: "Preview"), isEnabled: canPreview(files)) { preview(files) },
		]]

		if files.count == 1, files[0].isFolder {
			items[0].insert(Item(title: String(localized: "Open")) { open(files[0]) }, at: 0)
		}

		if isSearch, files.count == 1 {
			items[0].append(Item(title: String(localized: "Show in Files")) { showInFiles(files[0].path) })
		}

		items.append([
			Item(title: String(localized: "Get Info")) { showInfo(of: files, isSearch: isSearch) },
			Item(title: String(localized: "Copy Name")) { copyNames(of: files) },
		])

		if privileges.deleteFiles {
			items.append([Item(title: String(localized: "Delete…"), isEnabled: canDelete(files)) { delete(files) }])
		}

		return items
	}

	// MARK: - Uploads

	/// Whether the user may put files into the folder that is shown.
	var canUpload: Bool {
		files.canUpload(to: files.kind(of: files.folder))
	}

	var canCreateFolder: Bool {
		files.canCreateFolders(in: files.kind(of: files.folder))
	}

	func chooseUploads() {
		let folder = files.folder
		let panel = NSOpenPanel()

		panel.canChooseDirectories = canCreateFolder
		panel.allowsMultipleSelection = true
		panel.prompt = String(localized: "Upload")

		panel.begin { response in
			if response == .OK {
				upload(panel.urls, to: folder)
			}
		}
	}

	private func upload(_ urls: [URL], to folder: String) {
		for url in urls.sorted(using: KeyPathComparator(\.lastPathComponent, comparator: .localizedStandard)) {
			session.transfers.upload(url, to: folder)
		}
	}

	// MARK: - Dragging

	/// What gets dragged. The Finder receives files, and this server moves them.
	func dragItem(for file: RemoteFile) -> (any NSPasteboardWriting)? {
		let drag = DraggedFile(session: session.id, path: file.path)

		if canDownload([file]) {
			return FilePromise(file, drag: drag, transfers: session.transfers)
		} else if privileges.alterFiles {
			let item = NSPasteboardItem()

			item.setData(drag.data, forType: .wiredFile)

			return item
		} else {
			return nil
		}
	}

	func dropOperation(for pasteboard: NSPasteboard, to folder: String, kind: RemoteFile.Kind) -> NSDragOperation {
		if let paths = draggedPaths(on: pasteboard) {
			return files.canMove(paths, to: folder) ? .move : []
		}

		let urls = pasteboard.fileURLs

		guard !urls.isEmpty, files.canUpload(to: kind),
			files.canCreateFolders(in: kind) || !urls.contains(where: { $0.kind == .folder }) else { return [] }

		return .copy
	}

	func drop(_ pasteboard: NSPasteboard, to folder: String, kind: RemoteFile.Kind) -> Bool {
		guard dropOperation(for: pasteboard, to: folder, kind: kind) != [] else { return false }

		if let paths = draggedPaths(on: pasteboard) {
			files.move(paths, to: folder)
		} else {
			upload(pasteboard.fileURLs, to: folder)
		}

		return true
	}

	/// The files of a drag that comes from a server, which is only useful on the same one.
	private func draggedPaths(on pasteboard: NSPasteboard) -> [String]? {
		let files = (pasteboard.pasteboardItems ?? []).compactMap { $0.data(forType: .wiredFile).flatMap(DraggedFile.init) }

		guard !files.isEmpty else { return nil }

		return files.filter { $0.session == session.id }.map(\.path)
	}
}

extension NSPasteboard.PasteboardType {
	static let wiredFile = Self("com.zanka.wired.file")
}

private extension NSPasteboard {
	var fileURLs: [URL] {
		readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
	}
}

/// A file that is dragged within the application.
struct DraggedFile: Codable {
	var session: Session.ID
	var path: String

	init(session: Session.ID, path: String) {
		self.session = session
		self.path = path
	}

	init?(_ data: Data) {
		guard let file = try? JSONDecoder().decode(Self.self, from: data) else { return nil }

		self = file
	}

	var data: Data {
		do {
			return try JSONEncoder().encode(self)
		} catch {
			preconditionFailure("\(self) can't be encoded: \(error)")
		}
	}
}

/// A file that is downloaded to where the user drops it.
final class FilePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
	private let file: RemoteFile
	private let drag: DraggedFile
	private weak var transfers: Transfers?

	@MainActor
	init(_ file: RemoteFile, drag: DraggedFile, transfers: Transfers) {
		self.file = file
		self.drag = drag
		self.transfers = transfers
		super.init()

		let type = file.isFolder ? UTType.folder : UTType(filenameExtension: file.fileExtension, conformingTo: .data) ?? .data

		fileType = type.identifier
		delegate = self
	}

	override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
		super.writableTypes(for: pasteboard) + [.wiredFile]
	}

	override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
		type == .wiredFile ? drag.data : super.pasteboardPropertyList(forType: type)
	}

	func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
		(try? DownloadLocation.finalName(for: RemotePath.name(of: file.path))) ?? String(localized: "Download")
	}

	func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL) async throws {
		guard let transfers, await transfers.fulfilPromise(of: file, at: url) else { throw CocoaError(.userCancelled) }
	}
}
