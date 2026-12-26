import SwiftUI

/// The search for files on a server.
struct SearchView: View {
	let model: AppModel
	let session: Session
	@Bindable var search: FileSearch

	/// The order of the results is not that of the files, because only they have a column for the folder.
	@State private var order = FileOrder()
	@FocusState private var isFocused

	private var actions: FileActions { FileActions(model: model, session: session) }

	var body: some View {
		SplitPage(settings: model.settings, pane: .fileInfo, isShown: search.details.isShown) {
			VStack(spacing: 0) {
				input
				Divider()

				FileTable(files: search.results, version: .init(listing: search.version, kind: search.kind), columns: [.name, .location, .size], order: $order,
					selection: search.selection, select: { search.selection = $0 }, actions: actions)
					.overlay { placeholder }
			}
		} side: {
			FileInspector(details: search.details, actions: actions)
		}
		.background(Color(nsColor: .textBackgroundColor))
		.focusedSceneValue(\.searchFocus, $isFocused)
		.navigationSubtitle(search.searchedText == nil ? "" : search.results.summary)
		.toolbar {
			ToolbarItemGroup {
				let files = search.selectedFiles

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

			InfoToolbarItem(details: search.details)
		}
	}

	private var input: some View {
		HStack(spacing: 10) {
			TextField("Search", text: $search.text, prompt: Text("Name of a file or folder"))
				.accessibilityLabel("Search")
				.focusedOnOpening()
				.focused($isFocused)
				.onSubmit(search.start)

			Picker("Kind", selection: $search.kind) {
				Text("Any Kind").tag(FileSearch.Kind.any)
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
			LoadingView()
		} else if let text = search.searchedText {
			if search.hasResults, search.results.isEmpty {
				ContentUnavailableView("Nothing of This Kind", systemImage: "magnifyingglass", description: Text("The search has found files of other kinds."))
			} else if search.results.isEmpty {
				ContentUnavailableView.search(text: text)
			}
		} else {
			ContentUnavailableView("Search This Server", systemImage: "magnifyingglass", description: Text("Enter a part of the name of a file or folder."))
		}
	}
}

extension FocusedValues {
	/// Whether the field for the search has the focus.
	@Entry var searchFocus: FocusState<Bool>.Binding?
}
