import SwiftUI

/// The selected page of a server, below what the user has to know about the connection.
struct SessionView: View {
	let model: AppModel
	let session: Session
	let page: SessionPage

	var body: some View {
		VStack(spacing: 0) {
			if !session.isConnected {
				LostBanner(model: model, session: session)
				Divider()
			}

			if !session.invitations.isEmpty {
				InvitationBanner(session: session, invitations: session.invitations)
				Divider()
			}

			if !session.boards.bulletins.isEmpty {
				BulletinBanner(model: model, session: session, bulletins: session.boards.bulletins)
				Divider()
			}

			switch page {
			case .chat:
				ChatView(model: model, session: session, chat: session.publicChat)
					.id(session.publicChat.id)
			case .privateChat(let id):
				if let chat = session.privateChats.first(where: { $0.id == id }) {
					ChatView(model: model, session: session, chat: chat)
						.id(id)
				}
			case .messages:
				MessagesView(model: model, session: session, messages: session.messages)
			case .news:
				NewsView(model: model, session: session)
			case .boards:
				BoardsView(model: model, session: session, boards: session.boards)
			case .files:
				FilesView(model: model, session: session)
			case .search:
				SearchView(model: model, session: session, search: session.search)
			case .transfers:
				TransfersView(model: model, session: session)
			case .accounts:
				AccountsView(session: session, accounts: session.accounts)
			case .codes:
				InvitationCodesView(model: model, session: session, codes: session.codes)
			case .pages:
				PagesView(model: model, session: session, pages: session.pages)
			case .newFiles:
				NewFilesView(model: model, session: session, newFiles: session.newFiles)
			case .applications:
				ApplicationsView(model: model, session: session, applications: session.applications)
			case .connects:
				ConnectsView(model: model, session: session, connects: session.connects)
			case .serverSettings:
				ServerSettingsView(session: session, configuration: session.configuration)
			case .monitor:
				MonitorView(model: model, session: session, monitor: session.monitor)
			case .eventLog:
				EventLogView(model: model, session: session, log: session.eventLog)
			}

			if page != .transfers, let transfer = session.transfers.currentTransfer {
				Divider()
				TransferStrip(transfer: transfer, queuedCount: session.transfers.queuedCount) { model.show(.transfers, of: session) }
			}
		}
		.navigationTitle("\(page.title) – \(session.name)" as String)
	}
}

private extension SessionPage {
	var title: String {
		switch self {
		case .chat: String(localized: "Chat")
		case .privateChat: String(localized: "Private Chat")
		case .messages: String(localized: "Messages")
		case .news: String(localized: "News")
		case .boards: String(localized: "Boards")
		case .files: String(localized: "Files")
		case .search: String(localized: "Search")
		case .transfers: String(localized: "Transfers")
		case .accounts: String(localized: "Accounts")
		case .codes: String(localized: "Invitation Codes")
		case .pages: String(localized: "Sysop Pages")
		case .applications: String(localized: "Applications")
		case .connects: String(localized: "Last Connects")
		case .newFiles: String(localized: "New Files")
		case .serverSettings: String(localized: "Server Settings")
		case .monitor: String(localized: "Monitor")
		case .eventLog: String(localized: "Event Log")
		}
	}
}

private struct LostBanner: View {
	let model: AppModel
	let session: Session

	@State private var password = ""

	var body: some View {
		HStack(spacing: 6) {
			switch session.status {
			case .reconnecting:
				Text("Connecting again…")
				Spacer()
				LoadingView()
					.controlSize(.small)
			case .waiting:
				explanation(Text("Connecting again in a moment."))
				Button("Connect Now") { session.reconnect() }
			case .lost, .connected:
				explanation(nil)

				if session.isLoginRefused {
					SecureField("Password", text: $password, prompt: Text("Password"))
						.textFieldStyle(.roundedBorder)
						.accessibilityLabel("Password")
						.frame(width: 160)
						.onSubmit(connect)
				}

				Button("Connect Again", action: connect)
					.buttonStyle(.borderedProminent)
			}
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 6)
		.frame(minHeight: 48)
		.background(.yellow.opacity(0.2))
		.accessibilityElement(children: .contain)
	}

	private func explanation(_ next: Text?) -> some View {
		VStack(alignment: .leading, spacing: 1) {
			HStack(spacing: 6) {
				Text("Connection lost.")
					.fontWeight(.semibold)
				next
			}

			if !session.lossReason.isEmpty {
				Text(session.lossReason)
					.font(.callout)
					.lineLimit(2)
					.help(session.lossReason)
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}

	private func connect() {
		if password.isEmpty {
			session.reconnect()
		} else {
			model.reconnect(session, password: password)
			password = ""
		}
	}
}

/// The new topics that everybody on the server should see. Reading or closing them is enough.
private struct BulletinBanner: View {
	let model: AppModel
	let session: Session
	let bulletins: [BoardTopic]

	var body: some View {
		HStack(spacing: 10) {
			Image(systemName: "megaphone")
				.foregroundStyle(.tint)
				.accessibilityHidden(true)

			if let bulletin = bulletins.first {
				Text(bulletin.title)
					.fontWeight(.semibold)
				+ Text(verbatim: bulletin.first.title.isEmpty ? "" : "  " + bulletin.first.text.string.prefix(200).split(whereSeparator: \.isNewline).joined(separator: " "))
					.foregroundStyle(.secondary)
			}

			Spacer(minLength: 0)

			if bulletins.count > 1 {
				Text("and \(bulletins.count - 1) more")
					.foregroundStyle(.secondary)
					.fixedSize()
			}

			Button("Read") {
				guard let bulletin = bulletins.first else { return }

				model.show(.boards, of: session)
				session.boards.open(bulletin)

				if !session.isMember {
					session.boards.dismiss([bulletin])
				}
			}
			Button("Close", systemImage: "xmark") { session.boards.dismiss(bulletins) }
				.labelStyle(.iconOnly)
				.buttonStyle(.plain)
				.foregroundStyle(.secondary)
				.help("Mark as Read")
		}
		.lineLimit(1)
		.padding(.horizontal, 16)
		.frame(height: 48)
		.background(.tint.opacity(0.1))
		.accessibilityElement(children: .contain)
	}
}

/// The invitations to private chats. Several ones share a menu, so that the page keeps its place.
private struct InvitationBanner: View {
	let session: Session
	let invitations: [Session.Invitation]

	var body: some View {
		HStack(spacing: 8) {
			if invitations.count == 1, let invitation = invitations.first {
				AvatarView(nick: invitation.person.nick, icon: invitation.person.icon, size: 28)
				Text("\(invitation.person.nick) invites you to a private chat.")
					.lineLimit(1)
				Spacer()
				Button("Decline") { session.decline(invitation) }
				Button("Ignore") { session.ignore(invitation) }
					.help("Closes the invitation without an answer")
				Button("Join") { session.accept(invitation) }
					.buttonStyle(.borderedProminent)
			} else {
				Group {
					if nicks.count == 1 {
						Text("\(nicks[0]) invites you to private chats.")
					} else {
						Text("\(nicks.formatted(.list(type: .and))) invite you to private chats.")
					}
				}
				.lineLimit(1)
				Spacer()
				Menu("\(invitations.count) invitations") {
					InvitationSections(session: session, invitations: invitations)
				}
				.fixedSize()
			}
		}
		.padding(.horizontal, 16)
		.frame(height: 48)
		.background(.tint.opacity(0.1))
		.accessibilityElement(children: .contain)
	}

	private var nicks: [String] {
		var nicks: [String] = []

		for nick in invitations.map(\.person.nick) where !nicks.contains(nick) {
			nicks.append(nick)
		}

		return nicks
	}
}

/// What can be done with each invitation, for a menu.
struct InvitationSections: View {
	let session: Session
	let invitations: [Session.Invitation]

	var body: some View {
		ForEach(invitations) { invitation in
			Section("\(invitation.person.nick) invites you to a private chat.") {
				Button("Join") { session.accept(invitation) }
				Button("Decline") { session.decline(invitation) }
				Button("Ignore") { session.ignore(invitation) }
			}
		}
	}
}
