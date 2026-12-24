import SwiftUI

/// The search for files on a server.
struct SearchView: View {
	let model: AppModel
	let session: Session
	@Bindable var search: FileSearch

	@FocusState private var isFocused

	/// The order of the results is not that of the files, because only they have a column for the folder.
	@State private var order = FileOrder()

	private var actions: FileActions { FileActions(model: model, session: session) }

	var body: some View {
		HStack(spacing: 0) {
			VStack(spacing: 0) {
				input
				Divider()

				FileTable(files: search.results, version: "\(search.version) \(search.kind)", columns: [.name, .location, .size], order: $order,
					selection: search.selection, select: { search.selection = $0 }, actions: actions)
					.overlay { placeholder }
			}

			if search.details.isShown {
				Divider()
				FileInspector(details: search.details, actions: actions)
			}
		}
		.background(Color(nsColor: .textBackgroundColor))
		.navigationTitle("Search")
		.navigationSubtitle(search.searchedText == nil ? "" : search.results.summary)
		.toolbar {
			ToolbarItemGroup {
				let files = search.selectedFiles

				Toggle("Info", systemImage: "info.circle", isOn: Bindable(search.details).isShown)
					.help("Show the details of the selected files")
				Button("Show in Files") {
					if let file = files.first {
						actions.showInFiles(file.path)
					}
				}
				.disabled(files.count != 1)
				Button("Download", systemImage: "arrow.down.to.line") { actions.download(files) }
					.labelStyle(.titleAndIcon)
					.disabled(!actions.canDownload(files))
			}
		}
		.onAppear { isFocused = true }
	}

	private var input: some View {
		HStack(spacing: 10) {
			TextField("Search", text: $search.text, prompt: Text("Name of a file or folder"))
				.focused($isFocused)
				.onSubmit(search.start)

			Picker("Kind", selection: $search.kind) {
				Text("Any kind").tag(FileSearch.Kind.any)
				Text("Folders").tag(FileSearch.Kind.folder)
				Text("Documents").tag(FileSearch.Kind.document)
				Text("Audio").tag(FileSearch.Kind.audio)
				Text("Images").tag(FileSearch.Kind.image)
				Text("Movies").tag(FileSearch.Kind.movie)
			}
			.labelsHidden()
			.fixedSize()

			Button("Search", action: search.start)
				.buttonStyle(.borderedProminent)
				.disabled(!session.isConnected || search.text.isEmpty)
		}
		.controlSize(.large)
		.textFieldStyle(.roundedBorder)
		.padding(14)
	}

	@ViewBuilder
	private var placeholder: some View {
		if search.isSearching {
			ProgressView()
		} else if let text = search.searchedText, search.results.isEmpty {
			Text("Nothing found for “\(text)”")
				.foregroundStyle(.secondary)
		}
	}
}
