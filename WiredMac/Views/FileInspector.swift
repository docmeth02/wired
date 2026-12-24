import SwiftUI

/// The details of the selected files, which can be changed by those who may do that.
struct FileInspector: View {
	let details: FileDetails
	let actions: FileActions

	var body: some View {
		ScrollView {
			Group {
				if details.files.count == 1 {
					SingleFile(file: details.info?.file ?? details.files[0], info: details.info, actions: actions)
						// Other values from the server replace what was typed.
						.id("\(details.files[0].path) \(details.info?.hashValue ?? 0)")
				} else if details.files.isEmpty {
					Text("No selection")
						.foregroundStyle(.secondary)
						.frame(maxWidth: .infinity)
				} else {
					SeveralFiles(files: details.files, actions: actions)
						.id(details.files.map(\.path))
				}
			}
			.padding(18)
		}
		.scrollBounceBehavior(.basedOnSize)
		.frame(width: 260)
		.accessibilityElement(children: .contain)
		.accessibilityLabel("Info")
	}
}

private struct FileHeader: View {
	let symbolName: String
	let isFolder: Bool
	let name: String
	let summary: String

	var body: some View {
		VStack(alignment: .leading, spacing: 2) {
			Image(systemName: symbolName)
				.font(.system(size: 34))
				.foregroundStyle(isFolder ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
				.frame(height: 50)
				.accessibilityHidden(true)

			Text(name)
				.font(.system(size: 15, weight: .semibold))
				.textSelection(.enabled)
				.accessibilityAddTraits(.isHeader)
			Text(summary)
				.font(.callout)
				.foregroundStyle(.secondary)
		}
	}
}

private struct SingleFile: View {
	let file: RemoteFile
	let info: FileDetails.Info?
	let actions: FileActions

	@State private var name: String
	@State private var kind: RemoteFile.Kind
	@State private var comment: String

	init(file: RemoteFile, info: FileDetails.Info?, actions: FileActions) {
		self.file = file
		self.info = info
		self.actions = actions
		name = file.name
		kind = file.kind
		comment = info?.comment ?? ""
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			FileHeader(symbolName: file.symbolName, isFolder: file.isFolder, name: file.name, summary: "\(file.kindDescription), \(file.sizeDescription)")

			DetailGrid {
				DetailRow("Where", RemotePath.parent(of: file.path) == RemotePath.root ? actions.session.name : RemotePath.location(of: file.path))

				if let created = file.created {
					DetailRow("Created", created.relativeDescription)
				}

				if let modified = file.modified {
					DetailRow("Modified", modified.relativeDescription)
				}

				if let info {
					if !file.isFolder {
						DetailRow("Checksum", info.checksum.inTwoLines)
					}

					if !canEdit, !info.comment.isEmpty {
						DetailRow("Comment", info.comment)
					}
				}
			}

			buttons

			if canEdit, let info {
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
		VStack(alignment: .leading, spacing: 10) {
			LabeledField("Name") {
				TextField("Name", text: $name)
			}

			if actions.session.canSetFolderKinds {
				if file.isFolder {
					LabeledField("Type") {
						FolderKindPicker(selection: $kind)
					}
				}

				LabeledField("Comment") {
					TextField("Comment", text: $comment, axis: .vertical)
						.lineLimit(1...6)
				}
			}

			if name != file.name || kind != file.kind || comment != info.comment {
				HStack {
					Spacer()
					Button("Revert") {
						name = file.name
						kind = file.kind
						comment = info.comment
					}
					Button("Save") { actions.session.files.change(info, name: name, kind: kind, comment: comment) }
						.disabled(name != file.name && !RemotePath.isValidName(name))
				}
			}
		}
		.labelsHidden()
	}
}

private struct LabeledField<Content: View>: View {
	private let title: LocalizedStringKey
	private let content: Content

	init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
		self.title = title
		self.content = content()
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 3) {
			Text(title)
				.font(.callout)
				.foregroundStyle(.secondary)
				.accessibilityHidden(true)
			content
		}
	}
}

private struct SeveralFiles: View {
	let files: [RemoteFile]
	let actions: FileActions

	/// `nil` keeps the types as they are.
	@State private var kind: RemoteFile.Kind?

	var body: some View {
		let folders = files.filter(\.isFolder)

		VStack(alignment: .leading, spacing: 14) {
			FileHeader(symbolName: "doc.on.doc", isFolder: false, name: String(localized: "\(files.count) items"), summary: files.summary)

			Button("Download", systemImage: "arrow.down.to.line") { actions.download(files) }
				.buttonStyle(.borderedProminent)
				.disabled(!actions.canDownload(files))

			if !folders.isEmpty, actions.session.isConnected, actions.session.privileges.alterFiles, actions.session.canSetFolderKinds {
				Divider()

				LabeledField("Type of the folders") {
					Picker("Type of the folders", selection: $kind) {
						Text("Don't Change").tag(RemoteFile.Kind?.none)
						Text("Folder").tag(RemoteFile.Kind?.some(.folder))
						Text("Uploads folder").tag(RemoteFile.Kind?.some(.uploads))
						Text("Drop box").tag(RemoteFile.Kind?.some(.dropBox))
					}
					.labelsHidden()
				}

				if let kind {
					Button("Save") {
						actions.session.files.setKind(kind, of: folders)
						self.kind = nil
					}
				}
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}
}
