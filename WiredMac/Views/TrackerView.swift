import SwiftUI

/// The servers of a tracker.
struct TrackerView: View {
	let model: AppModel
	let name: String
	@Bindable var tracker: Tracker

	var body: some View {
		table
			.overlay { placeholder }
			.safeAreaInset(edge: .bottom, spacing: 0) {
				if tracker.isIncomplete {
					Text("The tracker has not sent all of its servers.")
						.font(.callout)
						.foregroundStyle(.secondary)
						.frame(maxWidth: .infinity)
						.padding(8)
						.background(.bar)
				}
			}
			.navigationTitle(name)
			.navigationSubtitle(tracker.servers.isEmpty ? "" : String(localized: "\(tracker.servers.count) servers"))
			.searchable(text: $tracker.searchText, prompt: Text("Search servers"))
			.toolbar {
				ToolbarItemGroup {
					if model.isConnecting {
						ProgressView()
							.controlSize(.small)
							.accessibilityLabel("Connecting")
					}

					if !tracker.categories.isEmpty {
						Picker("Category", selection: $tracker.category) {
							Text("All Categories").tag(String?.none)
							Divider()

							ForEach(tracker.categories, id: \.self) { category in
								Text(category).tag(Optional(category))
							}
						}
						.pickerStyle(.menu)
					}

					Button("Reload", systemImage: "arrow.clockwise") { tracker.load() }
						.help("Ask the tracker again")
						.disabled(tracker.isLoading)
					Button("Add Bookmark", systemImage: "bookmark") { model.addBookmark(for: tracker.selectedServer) }
						.help("Add a bookmark for the selected server")
						.disabled(!model.canAddBookmark(for: tracker.selectedServer))
					Button("Connect", systemImage: "arrow.right.circle") { connect(tracker.selectedServer) }
						.labelStyle(.titleAndIcon)
						.disabled(tracker.selectedServer?.address == nil || model.isConnecting)
				}
			}
			.onAppear(perform: tracker.loadIfNeeded)
			.id(ObjectIdentifier(tracker))
	}

	private var table: some View {
		Table(tracker.servers, selection: $tracker.selection, sortOrder: $tracker.order) {
			TableColumn("Server", value: \.name, comparator: .localizedStandard) { server in
				VStack(alignment: .leading, spacing: 1) {
					Text(server.name)
						.fontWeight(.medium)

					if !server.server.description.isEmpty {
						Text(server.server.description)
							.font(.callout)
							.foregroundStyle(.secondary)
					}
				}
				.lineLimit(1)
				.padding(.vertical, 3)
				.help(server.server.description)
			}
			.width(min: 160, ideal: 280)

			TableColumn("Category", value: \.server.category, comparator: .localizedStandard) { server in
				Text(server.server.category)
			}
			.width(min: 60, ideal: 110)

			TableColumn("Users", value: \.userCount) { number($0.server.userCount) }
				.width(min: 50, ideal: 75)
			.alignment(.numeric)
			TableColumn("Guests", value: \.guests) { answer($0.server.allowsGuests) }
				.width(min: 40, ideal: 55)
			TableColumn("Downloads", value: \.downloads) { answer($0.server.allowsDownloads) }
				.width(min: 50, ideal: 80)
			TableColumn("Files", value: \.fileCount) { number($0.server.fileCount) }
				.width(min: 50, ideal: 85)
			.alignment(.numeric)
			TableColumn("Size", value: \.fileSize) { server in
				Text(verbatim: server.server.fileSize?.byteDescription ?? "–")
					.monospacedDigit()
			}
			.width(min: 50, ideal: 70)
			.alignment(.numeric)
			TableColumn("Speed", value: \.speed) { server in
				Text(verbatim: server.server.speed.flatMap { $0 == 0 ? nil : Double($0).speedDescription } ?? "–")
					.monospacedDigit()
			}
			.width(min: 50, ideal: 75)
			.alignment(.numeric)
		}
		.tableStyle(.inset(alternatesRowBackgrounds: false))
		.contextMenu(forSelectionType: ListedServer.ID.self) { ids in
			let server = tracker.servers.first { ids.contains($0.id) }

			if let address = server?.address {
				Button("Connect") { connect(server) }
					.disabled(model.isConnecting)
				Button("Add Bookmark") { model.addBookmark(for: server) }
					.disabled(!model.canAddBookmark(for: server))
				Button("Copy Address") {
					NSPasteboard.general.clearContents()
					NSPasteboard.general.setString(address.url, forType: .string)
				}
			}
		} primaryAction: { ids in
			connect(tracker.servers.first { ids.contains($0.id) })
		}
		.accessibilityLabel("Servers")
		.focusedOnOpening()
	}

	private func number(_ value: (some BinaryInteger)?) -> some View {
		Text(verbatim: value.map { $0.formatted() } ?? "–")
			.monospacedDigit()
	}

	private func answer(_ value: Bool) -> some View {
		Text(value ? "Yes" : "No")
	}

	@ViewBuilder
	private var placeholder: some View {
		if tracker.isLoading, tracker.servers.isEmpty {
			LoadingView()
		} else if !tracker.isLoaded {
			ContentUnavailableView {
				Label("No Answer", systemImage: "exclamationmark.triangle")
			} description: {
				Text("The servers of the tracker could not be loaded.")
			} actions: {
				Button("Try Again", action: tracker.load)
			}
		} else if !tracker.hasServers {
			ContentUnavailableView("No Servers", systemImage: "server.rack", description: Text("No server has registered with this tracker."))
		} else if tracker.servers.isEmpty {
			if tracker.searchText.isEmpty {
				ContentUnavailableView("No Servers in This Category", systemImage: "server.rack")
			} else {
				ContentUnavailableView.search(text: tracker.searchText)
			}
		}
	}

	private func connect(_ server: ListedServer?) {
		if let server, let address = server.address {
			model.connect(to: address, allowsGuests: server.server.allowsGuests)
		}
	}
}

/// The servers that announce themselves on the local network. They are only looked for while this is shown.
struct LocalServersView: View {
	let model: AppModel
	let localServers: LocalServers

	@State private var selection: LocalServer?

	var body: some View {
		List(localServers.servers, selection: $selection) { server in
			Label(server.name.printableLine, systemImage: "server.rack")
				.padding(.vertical, 3)
		}
		.accessibilityLabel("Servers")
		.focusedOnOpening()
		.contextMenu(forSelectionType: LocalServer.self) { servers in
			if let server = servers.first {
				Button("Connect") { model.connect(to: server) }
					.disabled(model.isConnecting)
			}
		} primaryAction: { servers in
			servers.first.map(model.connect)
		}
		.overlay {
			if localServers.servers.isEmpty {
				if localServers.isSearching {
					ContentUnavailableView {
						LoadingView()
					} description: {
						Text("Searching for servers…")
					}
				} else {
					ContentUnavailableView("No Servers on This Network", systemImage: "server.rack",
						description: Text("Servers appear here as soon as they announce themselves."))
				}
			}
		}
		.navigationTitle("On This Network")
		.navigationSubtitle(localServers.servers.isEmpty ? "" : String(localized: "\(localServers.servers.count) servers"))
		.toolbar {
			Button("Connect", systemImage: "arrow.right.circle") { selection.map(model.connect) }
				.labelStyle(.titleAndIcon)
				.disabled(selection == nil || model.isConnecting)
		}
		.task { await localServers.update() }
	}
}

/// Asks for a tracker to list in the sidebar.
struct NewTrackerView: View {
	let model: AppModel

	@State var address: String
	@State private var name = ""
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			Text("Add Tracker")
				.font(.headline)

			LabeledField("Address") {
				TextField("Address", text: $address, prompt: Text(verbatim: "tracker.example.com"))
					.accessibilityLabel("Address")
					.focusedOnOpening()

				if !address.isEmpty, trackerAddress == nil {
					Text("This is not a valid address. Enter a name or an IP address, with a port if it is not \(String(ServerAddress.Service.tracker.defaultPort)).")
						.font(.callout)
						.foregroundStyle(.red)
						.fixedSize(horizontal: false, vertical: true)
				}
			}

			LabeledField("Name") {
				TextField("Name", text: $name, prompt: Text(verbatim: address))
					.accessibilityLabel("Name")
			}

			HStack {
				Spacer()
				Button("Cancel", role: .cancel) { dismiss() }
					.keyboardShortcut(.cancelAction)
				Button("Add") {
					if let address = trackerAddress {
						dismiss()
						model.addTracker(name: name.trimmingCharacters(in: .whitespaces), address: address)
					}
				}
				.keyboardShortcut(.defaultAction)
				.disabled(trackerAddress == nil)
			}
		}
		.textFieldStyle(.roundedBorder)
		.padding(20)
		.frame(width: 380)
	}

	private var trackerAddress: ServerAddress? {
		ServerAddress(address, of: .tracker)
	}
}
