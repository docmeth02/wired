import SwiftUI

/// The files that are new on a server, with many of a folder as a group.
struct NewFilesView: View {
	let model: AppModel
	let session: Session
	@Bindable var newFiles: NewFiles

	private var actions: FileActions { FileActions(model: model, session: session) }

	var body: some View {
		List(newFiles.canList ? newFiles.rows : [], selection: Binding(in: newFiles, \.selection, none: [])) { row in
			NewFileRow(row: row, isExpanded: newFiles.expanded.contains(row.id)) { [weak newFiles] in newFiles?.toggle(row.id) }
				.typeSelectEquivalent(Text(verbatim: RemotePath.name(of: row.id)))
		}
		.listStyle(.inset)
		.accessibilityLabel("New Files")
		.focusedOnOpening()
		.overlay { placeholder }
		.contextMenu(forSelectionType: NewFiles.Row.ID.self) { selection in
			menu(for: selection)
		} primaryAction: { selection in
			open(selection)
		}
		.onKeyPress(.rightArrow) { setExpanded(true) }
		.onKeyPress(.leftArrow) { setExpanded(false) }
		.navigationSubtitle(newFiles.canList && !newFiles.rows.isEmpty ? newFiles.shownFiles.map(\.file).summary : "")
		.toolbar { toolbar }
		.onAppear {
			newFiles.load()
			newFiles.see()
		}
		.onChange(of: newFiles.unseenCount) { newFiles.see() }
	}

	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		if newFiles.lastVisit != nil {
			ToolbarItem {
				Picker("Period", selection: $newFiles.period) {
					Text("Since the Last Visit").tag(NewFiles.Period.visit)
					Text("Last 30 Days").tag(NewFiles.Period.month)
				}
				.help("Choose since when files are listed")
			}
		}

		ToolbarItemGroup {
			let files = newFiles.files(of: newFiles.selection)

			Button("Reload", systemImage: "arrow.clockwise") { newFiles.load() }
				.help("Load the list again")
				.disabled(!newFiles.canList)
			Button("Show in Folder", systemImage: "folder") { showInFolder(newFiles.selection) }
				.help("Show the selected file in the folder that contains it")
				.disabled(!session.isConnected || newFiles.selection.count != 1)
			Button("Download", systemImage: "arrow.down.to.line") { actions.download(files) }
				.labelStyle(.titleAndIcon)
				.disabled(!actions.canDownload(files))
		}
	}

	@ViewBuilder
	private func menu(for selection: Set<NewFiles.Row.ID>) -> some View {
		let files = newFiles.files(of: selection)

		if !files.isEmpty {
			Button("Download") { actions.download(files) }
				.disabled(!actions.canDownload(files))

			if files.count == 1 {
				Button("Preview") { actions.preview(files) }
					.disabled(!actions.canPreview(files))
			}

			if selection.count == 1 {
				Button("Show in Folder") { showInFolder(selection) }
					.disabled(!session.isConnected)
			}

			Divider()
			Button("Copy Name") { actions.copyNames(of: files) }
		}
	}

	/// A group shows its files, and a file is downloaded like everywhere else.
	private func open(_ selection: Set<NewFiles.Row.ID>) {
		guard selection.count == 1, let row = newFiles.rows.first(where: { selection.contains($0.id) }) else { return }

		switch row.content {
		case .file(let file): actions.open(file.file)
		case .group: newFiles.toggle(row.id)
		}
	}

	private func showInFolder(_ selection: Set<NewFiles.Row.ID>) {
		guard let row = newFiles.rows.first(where: { selection.contains($0.id) }) else { return }

		if case .group(let group) = row.content, group.folder == nil {
			model.show(.files, of: session)
			session.files.open(group.path)
		} else {
			actions.showInFiles(row.id)
		}
	}

	private func setExpanded(_ isExpanded: Bool) -> KeyPress.Result {
		let groups = newFiles.rows.filter { row in
			if case .group = row.content { newFiles.selection.contains(row.id) } else { false }
		}

		groups.forEach { newFiles.setExpanded(isExpanded, $0.id) }

		return groups.isEmpty ? .ignored : .handled
	}

	@ViewBuilder
	private var placeholder: some View {
		if newFiles.canList, newFiles.rows.isEmpty {
			if newFiles.isLoading {
				LoadingView()
			} else if !newFiles.isLoaded {
				ContentUnavailableView("The New Files Are Not Known", systemImage: "sparkles", description: Text("The server has not listed them."))
			} else if newFiles.period == .visit, let date = newFiles.lastVisit {
				ContentUnavailableView("Nothing New", systemImage: "sparkles",
					description: Text("There are no new files since your last visit \(date.relativeDescription(in: .middleOfSentence))."))
			} else {
				ContentUnavailableView("Nothing New", systemImage: "sparkles", description: Text("There are no new files from the last 30 days."))
			}
		}
	}
}

private struct NewFileRow: View {
	let row: NewFiles.Row
	let isExpanded: Bool
	let toggle: () -> Void

	var body: some View {
		HStack(spacing: 10) {
			switch row.content {
			case .file(let file):
				content(icon: file.file, name: file.file.name, detail: row.group == nil ? RemotePath.location(of: file.file.path) : "",
					size: file.file.sizeDescription, date: file.found)
			case .group(let group):
				Button(isExpanded ? "Hide Files" : "Show Files", systemImage: "chevron.right", action: toggle)
					.labelStyle(.iconOnly)
					.buttonStyle(.borderless)
					.rotationEffect(.degrees(isExpanded ? 90 : 0))
				content(icon: group.folder, name: group.path == RemotePath.root ? String(localized: "Files") : RemotePath.name(of: group.path).printableLine,
					detail: [String(localized: "\(group.files.count { !$0.file.isFolder }) new files"), RemotePath.location(of: group.path)].filter { !$0.isEmpty }.joinedPhrases,
					size: group.files.map(\.file).sizeDescription ?? "", date: group.files[0].found)
			}
		}
		.padding(.leading, row.group == nil ? 0 : 28)
		.lineLimit(1)
		.padding(.vertical, 3)
		.accessibilityElement(children: .combine)
	}

	@ViewBuilder
	private func content(icon file: RemoteFile?, name: String, detail: String, size: String, date: Date) -> some View {
		FileIcon(.icon(for: file?.kind ?? .folder, path: file?.path ?? ""), size: 24)

		VStack(alignment: .leading, spacing: 0) {
			Text(name)
				.truncationMode(.middle)

			if !detail.isEmpty {
				Text(detail)
					.font(.callout)
					.foregroundStyle(.secondary)
			}
		}

		Spacer(minLength: 0)

		Group {
			Text(size)
				.monospacedDigit()
			Text(date.relativeDescription)
				.frame(minWidth: 130, alignment: .trailing)
		}
		.font(.callout)
		.foregroundStyle(.secondary)
		.fixedSize()
	}
}
