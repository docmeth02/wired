import SwiftUI

/// The details of the selected files, which can be changed by those who may do that.
struct FileInspector: View {
	let details: FileDetails
	let actions: FileActions

	var body: some View {
		ScrollView {
			Group {
				if details.files.count == 1 {
					SingleFile(file: details.info?.file ?? details.files[0], details: details, actions: actions)
						// Another file gets other fields, which may have the focus.
						.id(details.files[0].path)
				} else if details.files.isEmpty {
					Text("No selection")
						.foregroundStyle(.secondary)
						.frame(maxWidth: .infinity)
				} else {
					SeveralFiles(details: details, actions: actions)
				}
			}
			.padding(18)
		}
		.scrollBounceBehavior(.basedOnSize)
		.accessibilityElement(children: .contain)
		.accessibilityLabel("Info")
	}
}

private struct FileHeader: View {
	let icon: NSImage
	let name: String
	/// `nil` if there is nothing to add.
	let summary: String?

	var body: some View {
		VStack(alignment: .leading, spacing: 2) {
			FileIcon(icon, size: 56)

			Text(name)
				.font(.system(size: 15, weight: .semibold))
				.textSelection(.enabled)
				.accessibilityAddTraits(.isHeader)

			if let summary {
				Text(summary)
					.font(.callout)
					.foregroundStyle(.secondary)
			}
		}
	}
}

private struct SingleFile: View {
	let file: RemoteFile
	@Bindable var details: FileDetails
	let actions: FileActions

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			FileHeader(icon: .icon(for: file.kind, path: file.path), name: file.name, summary: [file.kindDescription, file.sizeDescription].joinedPhrases)

			DetailGrid {
				DetailRow("Where", RemotePath.parent(of: file.path) == RemotePath.root ? actions.session.name : RemotePath.location(of: file.path))

				if let created = file.created {
					DetailRow("Created", created.relativeDescription)
				}

				if let modified = file.modified {
					DetailRow("Modified", modified.relativeDescription)
				}

				if let info = details.info {
					if !file.isFolder {
						DetailRow("Checksum", info.checksum.inTwoLines)
					}

					if !canEdit, !info.comment.isEmpty {
						DetailRow("Comment", info.comment)
					}
				}
			}

			buttons

			if canEdit, let info = details.info {
				Divider()
				editor(info)
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}

	private var canEdit: Bool {
		actions.session.isConnected && actions.session.privileges.alterFiles
	}

	private var buttons: some View {
		HStack {
			Button("Download", systemImage: "arrow.down.to.line") { actions.download([file]) }
				.buttonStyle(.borderedProminent)
				.disabled(!actions.canDownload([file]))

			if file.isFolder {
				Button("Open") { actions.open(file) }
			} else if PreviewKind(file) != nil {
				Button("Preview") { actions.preview([file]) }
					.disabled(!actions.canPreview([file]))
			}
		}
	}

	private func editor(_ info: FileDetails.Info) -> some View {
		let name = binding(\.name, savedValue: file.name)

		return VStack(alignment: .leading, spacing: 10) {
			LabeledField("Name") {
				TextField("Name", text: name)
					.accessibilityLabel("Name")
			}

			if actions.session.canSetFolderKinds {
				if file.isFolder {
					LabeledField("Type") {
						FolderKindPicker(selection: binding(\.kind, savedValue: file.kind))
					}
				}

				LabeledField("Comment") {
					TextField("Comment", text: binding(\.comment, savedValue: info.comment), axis: .vertical)
						.accessibilityLabel("Comment")
						.lineLimit(1...6)
				}
			}

			SaveButtons(details: details, files: actions.session.files)
		}
		.labelsHidden()
	}

	/// What the user has changed, or else what is saved.
	private func binding<Value: Equatable>(_ keyPath: WritableKeyPath<FileDetails.Edit, Value?>, savedValue: Value) -> Binding<Value> {
		Binding(get: { details.edit[keyPath: keyPath] ?? savedValue },
			set: { details.edit[keyPath: keyPath] = $0 == savedValue ? nil : $0 })
	}
}

/// Appears when something was changed.
private struct SaveButtons: View {
	let details: FileDetails
	let files: Files

	var body: some View {
		if details.hasChanges {
			HStack {
				Spacer()
				Button("Revert") { details.edit = FileDetails.Edit() }
				Button("Save") { files.save(details.unsaved) }
					.keyboardShortcut("s")
					.disabled(!details.unsaved.canBeSaved)
			}
		}
	}
}

private struct SeveralFiles: View {
	@Bindable var details: FileDetails
	let actions: FileActions

	var body: some View {
		let files = details.files

		VStack(alignment: .leading, spacing: 14) {
			FileHeader(icon: NSImage(named: NSImage.multipleDocumentsName) ?? .icon(for: .file, path: ""),
				name: String(localized: "\(files.count) items"), summary: files.sizeDescription)

			Button("Download", systemImage: "arrow.down.to.line") { actions.download(files) }
				.buttonStyle(.borderedProminent)
				.disabled(!actions.canDownload(files))

			if files.contains(where: \.isFolder), actions.session.isConnected, actions.session.privileges.alterFiles, actions.session.canSetFolderKinds {
				Divider()

				LabeledField("Type of the folders") {
					Picker("Type of the folders", selection: $details.edit.kind) {
						Text("Don't Change").tag(RemoteFile.Kind?.none)
						Text("Folder").tag(RemoteFile.Kind?.some(.folder))
						Text("Uploads Folder").tag(RemoteFile.Kind?.some(.uploads))
						Text("Drop Box").tag(RemoteFile.Kind?.some(.dropBox))
					}
					.labelsHidden()
				}

				SaveButtons(details: details, files: actions.session.files)
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}
}
