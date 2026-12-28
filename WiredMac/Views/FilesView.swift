import SwiftUI

/// The files of a server, as a list or in columns.
struct FilesView: View {
	let model: AppModel
	let session: Session

	private var files: Files { session.files }

	private var actions: FileActions { FileActions(model: model, session: session) }

	var body: some View {
		SplitPage(settings: model.settings, pane: .fileInfo, isShown: files.details.isShown) {
			VStack(spacing: 0) {
				if session.has(.newFiles), files.folder == RemotePath.root {
					newFilesButton
					Divider()
				}

				Group {
					switch model.settings.filesStyle {
					case .list: FileList(files: files, settings: model.settings, actions: actions)
					case .columns: FileColumns(files: files, settings: model.settings, actions: actions)
					}
				}
				.overlay { placeholder }

				Divider()
				PathBar(files: files, serverName: session.name)
			}
		} side: {
			FileInspector(details: files.details, actions: actions)
		}
		.background(Color(nsColor: .textBackgroundColor))
		.navigationSubtitle(subtitle)
		.toolbar { toolbar }
		.onAppear {
			files.loadIfNeeded()

			if !NSApp.isMovingThroughList {
				let columns = model.settings.filesStyle == .columns ? files.columns : [files.folder]

				files.focusedColumn = columns.last { $0 == files.focusedColumn } ?? files.folder
			}
		}
		.onChange(of: model.settings.filesStyle) { files.styleChanged() }
	}

	private var newFilesButton: some View {
		let count = session.newFiles.newCount

		return Button { model.show(.newFiles, of: session) } label: {
			HStack(spacing: 7) {
				Label("New", systemImage: "sparkles")
				Text(count == 0 ? String(localized: "Nothing since your last visit") : String(localized: "\(count) new files"))
					.foregroundStyle(.secondary)
				Spacer(minLength: 0)
				Image(systemName: "chevron.right")
					.font(.system(size: 9, weight: .semibold))
					.foregroundStyle(.tertiary)
					.accessibilityHidden(true)
			}
			.padding(.horizontal, 16)
			.frame(height: 34)
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.help("Show the new files of this server")
	}

	@ViewBuilder
	private var placeholder: some View {
		if files.listing.files.isEmpty, model.settings.filesStyle == .list {
			if files.listing.isLoading {
				LoadingView()
			} else if session.isConnected {
				ContentUnavailableView("No Files", systemImage: "folder",
					description: Text(actions.canUpload ? "Drag files here to upload them." : "This folder is empty."))
					// The list below it takes the files, and has a menu.
					.allowsHitTesting(false)
			}
		}
	}

	private var subtitle: String {
		var parts = [files.listing.files.summary]

		if let available = files.listing.available {
			parts.append(String(localized: "\(available.byteDescription) available"))
		}

		let contents = parts.joinedPhrases

		// The title has the name of the server.
		return files.folder == RemotePath.root ? contents : "\(RemotePath.name(of: files.folder).printableLine) · \(contents)"
	}

	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		@Bindable var settings = model.settings

		ToolbarItemGroup {
			Button("Back", systemImage: "chevron.left") { files.goBack() }
				.help("Back")
				.disabled(!files.canGoBack)
			Button("Forward", systemImage: "chevron.right") { files.goForward() }
				.help("Forward")
				.disabled(!files.canGoForward)
		}

		ToolbarItem {
			Picker("View", selection: $settings.filesStyle) {
				Label("List", systemImage: "list.bullet").tag(FilesStyle.list)
				Label("Columns", systemImage: "rectangle.split.3x1").tag(FilesStyle.columns)
			}
			.pickerStyle(.segmented)
			.accessibilityLabel("View")
			.help("Show the files as a list or in columns")
		}

		ToolbarItemGroup {
			Button("Reload", systemImage: "arrow.clockwise") { files.reload() }
				.help("Load the list again")
				.disabled(!session.isConnected)
			Button("New Folder", systemImage: "folder.badge.plus") { model.sheet = .newFolder(session, folder: session.files.folder) }
				.help("New Folder")
				.disabled(!actions.canCreateFolder)
			Button("Upload", systemImage: "arrow.up.to.line") { actions.chooseUploads() }
				.labelStyle(.titleAndIcon)
				.disabled(!actions.canUpload)
		}

		InfoToolbarItem(details: files.details)
	}
}

/// Shows or hides what is known about the selected files. It is apart from what is done with them.
struct InfoToolbarItem: ToolbarContent {
	@Bindable var details: FileDetails

	var body: some ToolbarContent {
		if #available(macOS 26, *) {
			ToolbarSpacer(.fixed)
		}

		ToolbarItem {
			Toggle("Info", systemImage: "sidebar.trailing", isOn: $details.isShown)
				.help("Show the details of the selected files")
		}
	}
}

private struct FileList: View {
	let files: Files
	@Bindable var settings: Settings
	let actions: FileActions

	var body: some View {
		FileTable(files: files.listing.files, version: .init(listing: files.listing.version), columns: [.name, .kind, .modified, .size],
			order: $settings.fileOrder, selection: files.selection, select: { files.selection = $0 }, actions: actions, newPaths: actions.session.newFiles.newPaths,
			folder: FileTable.Folder(path: files.folder, kind: files.kind(of: files.folder)), hasFocus: files.focusedColumn != nil,
			didFocus: { files.focusedColumn = files.folder })
			.id(files.folder)
	}
}

private struct FileColumns: View {
	let files: Files
	@Bindable var settings: Settings
	let actions: FileActions

	var body: some View {
		ScrollViewReader { reader in
			ScrollView(.horizontal) {
				HStack(spacing: 0) {
					ForEach(Array(files.columns.enumerated()), id: \.element) { index, column in
						let width = width(ofColumn: index)

						table(for: column)
							.frame(width: width.wrappedValue)
							.id(column)
						WidthDivider(width: width, range: 120...600, label: "Column width")
					}
				}
			}
			.onChange(of: files.folder, initial: true) {
				reader.scrollTo(files.folder, anchor: .trailing)
				files.loadIfNeeded()
			}
		}
	}

	private func width(ofColumn index: Int) -> Binding<Double> {
		Binding(get: { settings.widths["column \(index)"] ?? 230 }, set: { settings.widths["column \(index)"] = $0 })
	}

	private func table(for column: String) -> some View {
		let listing = files.listings[column] ?? Files.Listing()

		return FileTable(files: listing.files, version: .init(listing: listing.version), order: $settings.fileOrder, selection: selection(in: column),
			select: { files.select($0, inColumn: column) }, actions: actions, newPaths: actions.session.newFiles.newPaths,
			folder: FileTable.Folder(path: column, kind: files.kind(of: column)),
			moveFocus: { files.moveFocus(from: column, forward: $0) }, hasFocus: files.focusedColumn == column,
			didFocus: { files.focusedColumn = column })
	}

	/// The selected files, or the folder whose files are in the next column.
	private func selection(in column: String) -> Set<String> {
		if files.selection.contains(where: { RemotePath.parent(of: $0) == column }) {
			return files.selection
		}

		return Set(files.columns.filter { $0 != RemotePath.root && RemotePath.parent(of: $0) == column })
	}
}

/// The folders on the way to the one that is shown.
private struct PathBar: View {
	let files: Files
	let serverName: String

	var body: some View {
		ScrollViewReader { reader in
			ScrollView(.horizontal) {
				HStack(spacing: 4) {
					ForEach(files.columns, id: \.self) { folder in
						if folder != RemotePath.root {
							Image(systemName: "chevron.right")
								.font(.system(size: 8, weight: .semibold))
								.foregroundStyle(.tertiary)
								.accessibilityHidden(true)
						}

						Button(folder == RemotePath.root ? serverName : RemotePath.name(of: folder).printableLine) { files.open(folder) }
							.buttonStyle(.plain)
							.foregroundStyle(folder == files.folder ? .primary : .secondary)
							.id(folder)
					}
				}
				.font(.callout)
				.padding(.horizontal, 16)
				.frame(height: 28)
			}
			.scrollIndicators(.never)
			.onChange(of: files.folder, initial: true) { reader.scrollTo(files.folder) }
		}
		.accessibilityElement(children: .contain)
		.accessibilityLabel("Path")
	}
}

/// Asks for the name and the type of a new folder.
struct NewFolderView: View {
	let session: Session
	/// Where the user has asked for it. Another folder may be shown by now.
	let folder: String

	@State private var name = String(localized: "Untitled")
	@State private var kind = RemoteFile.Kind.folder
	@State private var hasChosenKind = false
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		SheetFrame("New Folder") {
			LabeledField("Name") {
				TextField("Name", text: $name)
					.accessibilityLabel("Name")
					.focusedOnOpening()
			}

			if session.canSetFolderKinds {
				LabeledField("Type") {
					FolderKindPicker(selection: Binding(get: { kind }, set: { newValue in
						kind = newValue
						hasChosenKind = true
					}))
					.labelsHidden()
				}
			}
		} buttons: {
			Button("Cancel", role: .cancel) { dismiss() }
				.keyboardShortcut(.cancelAction)
			Button("Create") {
				session.files.createFolder(name, kind: kind, in: folder)
				dismiss()
			}
			.keyboardShortcut(.defaultAction)
			.disabled(!session.isConnected || !RemotePath.isValidName(name))
		}
		.onChange(of: name) {
			if !hasChosenKind, session.canSetFolderKinds {
				kind = RemoteFile.Kind(forFolderNamed: name)
			}
		}
	}
}

struct FolderKindPicker: View {
	@Binding var selection: RemoteFile.Kind

	var body: some View {
		Picker("Type", selection: $selection) {
			Text("Folder").tag(RemoteFile.Kind.folder)
			Text("Uploads Folder").tag(RemoteFile.Kind.uploads)
			Text("Drop Box").tag(RemoteFile.Kind.dropBox)
		}
		.accessibilityLabel("Type")
	}
}
