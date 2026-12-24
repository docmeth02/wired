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
			.navigationSubtitle(tracker.isLoaded ? String(localized: "\(tracker.servers.count) servers") : "")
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
					Button("Add Bookmark", systemImage: "bookmark") { addBookmark(tracker.selectedServer) }
						.help("Add a bookmark for the selected server")
						.disabled(!canAddBookmark(tracker.selectedServer))
					Button("Connect") { connect(tracker.selectedServer) }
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
				.width(min: 40, ideal: 50)
			TableColumn("Guests", value: \.guests) { answer($0.server.allowsGuests) }
				.width(min: 40, ideal: 55)
			TableColumn("Downloads", value: \.downloads) { answer($0.server.allowsDownloads) }
				.width(min: 40, ideal: 75)
			TableColumn("Files", value: \.fileCount) { number($0.server.fileCount) }
				.width(min: 40, ideal: 60)
			TableColumn("Size", value: \.fileSize) { server in
				Text(server.server.fileSize.map { Int64(clamping: $0).formatted(.byteCount(style: .file)) } ?? "–")
					.monospacedDigit()
			}
			.width(min: 50, ideal: 70)
			TableColumn("Speed", value: \.speed) { server in
				Text(server.server.speed.map { $0 == 0 ? "–" : "\(Int64($0).formatted(.byteCount(style: .file)))/s" } ?? "–")
					.monospacedDigit()
			}
			.width(min: 50, ideal: 75)
		}
		.contextMenu(forSelectionType: ListedServer.ID.self) { ids in
			let server = tracker.servers.first { ids.contains($0.id) }

			if let address = server?.address {
				Button("Connect") { connect(server) }
					.disabled(model.isConnecting)
				Button("Add Bookmark") { addBookmark(server) }
					.disabled(!canAddBookmark(server))
				Button("Copy Address") {
					NSPasteboard.general.clearContents()
					NSPasteboard.general.setString(address.url, forType: .string)
				}
			}
		} primaryAction: { ids in
			connect(tracker.servers.first { ids.contains($0.id) })
		}
	}

	private func number(_ value: (some BinaryInteger)?) -> some View {
		Text(value.map { $0.formatted() } ?? "–")
			.monospacedDigit()
	}

	private func answer(_ value: Bool) -> some View {
		Text(value ? "Yes" : "No")
	}

	@ViewBuilder
	private var placeholder: some View {
		if tracker.isLoading, tracker.servers.isEmpty {
			ProgressView()
		} else if tracker.isLoaded, tracker.servers.isEmpty {
			Text("No servers")
				.foregroundStyle(.secondary)
		} else if !tracker.isLoaded {
			Button("Try Again", action: tracker.load)
		}
	}

	private func connect(_ server: ListedServer?) {
		if let server, let address = server.address {
			model.connect(to: address, allowsGuests: server.server.allowsGuests)
		}
	}

	private func canAddBookmark(_ server: ListedServer?) -> Bool {
		server?.address.map { !model.hasBookmark(of: $0) } ?? false
	}

	private func addBookmark(_ server: ListedServer?) {
		if let server, let address = server.address {
			model.addBookmark(name: server.name, address: address)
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
				Text("No servers on this network")
					.foregroundStyle(.secondary)
			}
		}
		.navigationTitle("On This Network")
		.navigationSubtitle("\(localServers.servers.count) servers")
		.toolbar {
			Button("Connect") { selection.map(model.connect) }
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
			}

			LabeledField("Name") {
				TextField("Name", text: $name, prompt: Text(verbatim: address))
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
