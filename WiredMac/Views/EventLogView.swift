import SwiftUI

/// What somebody did to a server or to others, with all that is known about the selected event beside it.
struct EventLogView: View {
	let model: AppModel
	let session: Session
	@Bindable var log: EventLog

	var body: some View {
		SplitPage(settings: model.settings, pane: .people, isShown: log.selected != nil) {
			VStack(spacing: 0) {
				OutdatedNote(refresher: log.refresher)
				filters
				Divider()
				table
					.overlay { placeholder }
				Divider()
				footer
			}
		} side: {
			if let event = log.selected {
				EventDetails(event: event, close: { log.selection = nil }) { actions(event) }
					.id(event.id)
			}
		}
		.searchable(text: $log.filter.search, prompt: Text("Search events"))
		.navigationSubtitle(log.isLoaded && !log.events.isEmpty ? String(localized: "\(log.events.count) events loaded") : "")
		.toolbar {
			ToolbarItem {
				Button("Reload", systemImage: "arrow.clockwise") { log.load() }
					.help("Load the list again")
					.disabled(!log.canLoad)
			}
		}
		.onVisibilityChange { [weak log] in log?.isShown = $0 }
	}

	private var filters: some View {
		HStack(spacing: 12) {
			Picker("Events", selection: $log.filter.group) {
				Text("All Events").tag(ServerEvent.Group?.none)
				Divider()

				ForEach(ServerEvent.Group.allCases, id: \.self) { group in
					Text(verbatim: group.title).tag(ServerEvent.Group?.some(group))
				}
			}
			.labelsHidden()
			.accessibilityLabel("Events")
			.fixedSize()

			TextField("Login", text: $log.filter.login, prompt: Text("Login"))
				.textFieldStyle(.roundedBorder)
				.frame(maxWidth: 180)
				.accessibilityLabel("Login")
				.help("Show only what this account did, or what was done to it")

			Spacer(minLength: 0)

			Button("Show All") { log.filter = EventFilter() }
				.disabled(log.filter.isEmpty)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 8)
	}

	private var table: some View {
		Table(log.events, selection: Binding(in: log, \.selection, none: nil)) {
			TableColumn("Date") { event in
				Text(verbatim: event.date.relativeDescription)
					.monospacedDigit()
					.onAppear { log.reached(event) }
			}
			.width(min: 100, ideal: 150)
			TableColumn("Event") { event in
				Label {
					Text(verbatim: event.title)
				} icon: {
					Image(systemName: event.kind?.group.image ?? "questionmark.circle")
						.accessibilityHidden(true)
				}
				.help(event.title)
			}
			.width(min: 120, ideal: 190)
			// The login before the nick, which anybody can choose.
			TableColumn("Login") { event in EventCell(text: event.actor, isLogin: event[.login] != nil) }
			TableColumn("Nick") { event in EventCell(text: event[.nick]) }
			TableColumn("Concerns") { event in EventCell(text: event.concerns) }
				.width(min: 100, ideal: 200)
		}
		.accessibilityLabel("Event Log")
		.contextMenu(forSelectionType: ServerEvent.ID.self) { selection in
			if let event = log.events.first(where: { selection.contains($0.id) }) {
				actions(event)
			}
		}
	}

	@ViewBuilder
	private var placeholder: some View {
		if !log.canLoad {
			if session.isConnected {
				Text("You may not see the event log of this server.")
					.foregroundStyle(.secondary)
			}
		} else if !log.isLoaded {
			if log.isLoading, log.events.isEmpty {
				LoadingView()
			}
		} else if log.events.isEmpty {
			if log.keptTime == 0 {
				ContentUnavailableView("The Event Log Is Switched Off", systemImage: "list.bullet.rectangle")
			} else if log.filter.isEmpty {
				ContentUnavailableView("No Events", systemImage: "list.bullet.rectangle")
			} else {
				ContentUnavailableView("No Matching Events", systemImage: "magnifyingglass")
			}
		}
	}

	private var footer: some View {
		HStack {
			if log.isLoaded, log.keptTime != 0 {
				Text(log.keptTime.map { String(localized: "Events are kept for \(ServerSetting.duration(ofSeconds: String($0))).") } ?? String(localized: "Events are kept without a time limit."))
					.font(.callout)
					.foregroundStyle(.secondary)
			}

			Spacer()

			if log.isLoadingOlder {
				LoadingView()
					.controlSize(.small)
			}

			Button("Load Older Events", action: log.loadOlder)
				.disabled(!log.canLoad || !log.isLoaded || !log.hasMore || log.isLoadingOlder)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 10)
	}

	@ViewBuilder
	private func actions(_ event: ServerEvent) -> some View {
		if let login = event.value(.login), !login.isEmpty {
			Button("Show Events of “\(login.printableLine)”") { log.filter = EventFilter(login: login) }
		}

		if let user = event.value(.user), !user.isEmpty, user != event.value(.login) {
			Button("Show Events of “\(user.printableLine)”") { log.filter = EventFilter(login: user) }
		}

		if let (key, value) = event.replacedSetting, session.canChangeSettings {
			Button("Restore the Old Value…") {
				session.configuration.restore(value, for: key)
				model.show(.serverSettings, of: session)
			}
		}
	}
}

private struct EventCell: View {
	let text: String?
	/// What stands in place of a login must not look like one.
	var isLogin = true

	var body: some View {
		Text(verbatim: text ?? "")
			.italic(!isLogin)
			.foregroundStyle(isLogin ? .primary : .secondary)
			.accessibilityLabel(isLogin ? Text(verbatim: text ?? "") : Text("In the file wired.conf"))
			.truncationMode(.middle)
			.help(text ?? "")
	}
}

/// Every field on its own, so that a name can't pretend to be something else.
private struct EventDetails<Actions: View>: View {
	let event: ServerEvent
	let close: () -> Void
	@ViewBuilder let actions: Actions

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 14) {
				HStack(alignment: .top) {
					Text(verbatim: event.title)
						.font(.system(size: 15, weight: .semibold))
						.fixedSize(horizontal: false, vertical: true)
						.accessibilityAddTraits(.isHeader)
					Spacer(minLength: 0)
					Button("Close", systemImage: "xmark", action: close)
						.keyboardShortcut(.cancelAction)
						.help("Close")
						.labelStyle(.iconOnly)
						.buttonStyle(.borderless)
				}

				DetailGrid {
					DetailRow("Date", event.date.fullDescription)

					ForEach(event.details, id: \.field) { detail in
						DetailRow(detail.field.title, detail.text)
					}
				}

				VStack(alignment: .leading) { actions }
			}
			.padding(18)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.scrollBounceBehavior(.basedOnSize)
	}
}
