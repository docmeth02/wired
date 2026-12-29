import SwiftUI

/// What everybody on a server is doing, and who is banned.
struct MonitorView: View {
	let model: AppModel
	let session: Session
	@Bindable var monitor: Monitor

	var body: some View {
		VStack(spacing: 0) {
			OutdatedNote(refresher: monitor.refresher)

			Group {
				switch monitor.part {
				case .users:
					SplitPage(settings: model.settings, pane: .people, isShown: session.inspectedPerson != nil) {
						users
					} side: {
						if let person = session.inspectedPerson {
							UserInfoView(model: model, session: session, person: person)
						}
					}
				case .bans: bans
				}
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
			.overlay { placeholder }
		}
		.background(Color(nsColor: .textBackgroundColor))
		.navigationSubtitle(summary)
		.toolbar {
			ToolbarItemGroup {
				if monitor.parts.count > 1 {
					Picker("Show", selection: $monitor.part) {
						Text("Users").tag(Monitor.Part.users)
						Text("Bans").tag(Monitor.Part.bans)
					}
					.pickerStyle(.segmented)
					.accessibilityLabel("Show")
				}

				Button("Reload", systemImage: "arrow.clockwise") { monitor.load() }
					.help("Load the list again")
					.disabled(!monitor.canLoad)
			}
		}
		.onVisibilityChange { [weak monitor] in monitor?.isShown = $0 }
		.alert("Do you want to lift this ban?", isPresented: isAsking, presenting: monitor.question) { ban in
			Button("Lift Ban") { monitor.lift(ban) }
			Button("Cancel", role: .cancel) {}
		} message: { ban in
			Text("“\(ban.nameDescription)” can connect again at once.")
		}
	}

	private var isAsking: Binding<Bool> {
		Binding(get: { monitor.question != nil }, set: { newValue in
			if !newValue {
				monitor.question = nil
			}
		})
	}

	private var summary: String {
		guard monitor.date != nil else { return "" }

		return switch monitor.part {
		case .users: String(localized: "\(monitor.rows.count) users")
		case .bans: String(localized: "\(monitor.bans.count) bans")
		}
	}

	@ViewBuilder
	private var placeholder: some View {
		if !monitor.canLoad {
			if session.isConnected {
				Text("You may not see what others are doing on this server.")
					.foregroundStyle(.secondary)
			}
		} else if monitor.date == nil {
			if monitor.isLoading {
				LoadingView()
			}
		} else if monitor.part == .bans, monitor.bans.isEmpty {
			ContentUnavailableView("Nobody Is Banned", systemImage: "hand.raised")
		}
	}

	// MARK: - Users

	private var users: some View {
		VStack(spacing: 0) {
			if let totals = monitor.totals {
				TotalsView(totals: totals)
				Divider()
			}

			List(monitor.rows, selection: Binding(in: monitor, \.selection, none: nil)) { row in
				MonitorRow(row: row, date: monitor.date ?? .now, isOwn: session.isOwn(row.person))
					.typeSelectEquivalent(Text(verbatim: row.person.nick))
			}
			.listStyle(.inset)
			.accessibilityLabel("Users")
			.focusedOnOpening()
			.contextMenu(forSelectionType: UserID.self) { selection in
				if let person = person(in: selection) {
					PersonActions(model: model, session: session, person: person)
				}
			} primaryAction: { selection in
				if let person = person(in: selection), session.canInspect {
					session.inspect(person)
				}
			}
		}
	}

	private func person(in selection: Set<UserID>) -> Person? {
		monitor.rows.first { selection.contains($0.id) }?.person
	}

	// MARK: - Bans

	private var bans: some View {
		VStack(spacing: 0) {
			Table(monitor.bans, selection: Binding(in: monitor, \.selectedBan, none: nil)) {
				TableColumn("Login") { BanCell(text: $0.login) }
				TableColumn("Nick") { BanCell(text: $0.nick) }
				TableColumn("Reason") { BanCell(text: $0.reason) }
					.width(min: 80, ideal: 180)
				TableColumn("Banned By") { BanCell(text: $0.bannedByDescription) }
				TableColumn("Time Left") { ban in
					Text(verbatim: monitor.timeLeft(of: ban).timeLeftDescription)
						.monospacedDigit()
						.help(String(localized: "Until \(ban.end.relativeDescription(in: .middleOfSentence))"))
				}
				TableColumn("Address") { BanCell(text: $0.address) }
			}
			.accessibilityLabel("Bans")
			.contextMenu(forSelectionType: Ban.ID.self) { selection in
				if let ban = ban(in: selection) {
					Button("Lift Ban…") { monitor.question = ban }
				}
			}

			Divider()

			HStack {
				SettingsNote("Permanent bans, which are in the file “banlist” on the server, are not listed here.")
					// Or the height that it needs in the narrowest column would enlarge the window.
					.frame(minWidth: 240, maxWidth: .infinity, alignment: .leading)
				Button("Lift Ban…") { monitor.question = ban(in: Set([monitor.selectedBan].compactMap(\.self))) }
					.disabled(monitor.selectedBan == nil || !monitor.canLoad)
			}
			.padding(.horizontal, 16)
			.padding(.vertical, 10)
		}
	}

	private func ban(in selection: Set<Ban.ID>) -> Ban? {
		monitor.bans.first { selection.contains($0.id) }
	}
}

/// What has happened since the server was started.
private struct TotalsView: View {
	let totals: ServerTotals

	var body: some View {
		HStack(alignment: .top, spacing: 24) {
			value("Running since", totals.start?.relativeDescription)
			value("Logins", totals.logins?.formatted())
			value("Downloads", totals.downloads?.formatted())
			value("Uploads", totals.uploads?.formatted())
			value("Sent", totals.sent?.byteDescription)
			value("Received", totals.received?.byteDescription)
			Spacer(minLength: 0)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 10)
	}

	@ViewBuilder
	private func value(_ title: LocalizedStringKey, _ text: String?) -> some View {
		if let text {
			VStack(alignment: .leading, spacing: 1) {
				Text(title)
					.font(.caption)
					.foregroundStyle(.secondary)
				Text(verbatim: text)
					.monospacedDigit()
			}
			.lineLimit(1)
			.accessibilityElement(children: .combine)
		}
	}
}

private struct MonitorRow: View {
	let row: Monitor.Row
	/// The time on the server.
	let date: Date
	let isOwn: Bool

	private var person: Person { row.person }

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack(spacing: 10) {
				AvatarView(nick: person.nick, icon: person.icon, size: 28)
					.opacity(person.isIdle ? 0.5 : 1)

				VStack(alignment: .leading, spacing: 0) {
					HStack(spacing: 5) {
						Text(person.nick)
							.fontWeight(.semibold)

						if isOwn {
							Text("(you)")
								.foregroundStyle(.secondary)
						}
					}

					// Apart from the nick, which could say the same.
					Text([person.login, person.kindDescription, row.activity.clientVersion.clientDescription].compactMap(\.self).filter { !$0.isEmpty }.joinedPhrases)
						.font(.callout)
						.foregroundStyle(.secondary)
				}

				Spacer(minLength: 0)

				VStack(alignment: .trailing, spacing: 0) {
					if person.isIdle, let active = row.activity.activeDate {
						Text("Idle for \(active.elapsedTime(at: date))")
					} else {
						Text("person.active")
					}

					if let login = row.activity.loginDate {
						Text("Online for \(login.elapsedTime(at: date))")
							.foregroundStyle(.secondary)
					}
				}
				.font(.callout)
				.monospacedDigit()
				.fixedSize()
			}
			.accessibilityElement(children: .combine)

			ForEach(row.transfers.indices, id: \.self) { index in
				UserTransferRow(transfer: row.transfers[index])
					.padding(.leading, 38)
			}
		}
		.lineLimit(1)
		.padding(.vertical, 4)
	}
}

private struct UserTransferRow: View {
	let transfer: UserTransfer

	var body: some View {
		HStack(spacing: 8) {
			Image(systemName: transfer.isUpload ? "arrow.up.circle" : "arrow.down.circle")
				.foregroundStyle(.secondary)
				.accessibilityLabel(transfer.isUpload ? "Upload" : "Download")

			ViewThatFits(in: .horizontal) {
				HStack(spacing: 8) {
					name
						.frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
					progress
				}

				VStack(alignment: .leading, spacing: 2) {
					name
					progress
				}
			}
		}
		.font(.callout)
		.accessibilityElement(children: .combine)
	}

	private var name: some View {
		Text(transfer.path.split(separator: "/").last.map(String.init) ?? transfer.path)
			.truncationMode(.middle)
			.help(transfer.path)
	}

	private var progress: some View {
		HStack(spacing: 8) {
			if case .running(let transferred, _) = transfer.state {
				ProgressView(value: min(Double(transferred), Double(transfer.size)), total: max(Double(transfer.size), 1))
					.frame(width: 100)
					.accessibilityHidden(true)
			}

			Text(status)
				.foregroundStyle(.secondary)
				.monospacedDigit()
				.frame(minWidth: 210, alignment: .leading)
		}
	}

	private var status: String {
		switch transfer.state {
		case .running(let transferred, let speed):
			String(localized: "\(transferred.byteDescription) of \(transfer.size.byteDescription), \(speed.byteDescription)/s")
		case .queued(let position?): String(localized: "Queued by the server at position \(position)")
		case .queued(nil): String(localized: "In the queue")
		case .waiting: String(localized: "Waiting for the client")
		case .unknown: transfer.size.byteDescription
		}
	}
}

private struct BanCell: View {
	let text: String

	var body: some View {
		Text(verbatim: text)
			.help(text)
	}
}

private extension Ban {
	/// The login before the nick, which anybody can choose.
	var nameDescription: String {
		login.isEmpty ? nick : nick.isEmpty || nick == login ? login : "\(login) (\(nick))"
	}

	var bannedByDescription: String {
		bannedByLogin.isEmpty ? bannedByNick : bannedByNick.isEmpty || bannedByNick == bannedByLogin ? bannedByLogin : "\(bannedByLogin) (\(bannedByNick))"
	}
}

private extension TimeInterval {
	/// "23 min", rounded up so that it never says that nothing is left.
	var timeLeftDescription: String {
		let minutes = (self / 60).rounded(.up)

		return Duration.seconds(max(minutes, 1) * 60).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
	}
}
