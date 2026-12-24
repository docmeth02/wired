import SwiftUI

/// The selected page of a server, below what the user has to know about the connection.
struct SessionView: View {
	let model: AppModel
	let session: Session
	let page: SessionPage

	var body: some View {
		VStack(spacing: 0) {
			if !session.isConnected {
				LostBanner(session: session)
				Divider()
			}

			ForEach(session.invitations) { invitation in
				InvitationBanner(session: session, invitation: invitation)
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
			case .files:
				FilesView(model: model, session: session)
			case .search:
				SearchView(model: model, session: session, search: session.search)
			case .transfers:
				TransfersView(model: model, session: session)
			case .accounts:
				AccountsView(session: session, accounts: session.accounts)
			}

			if page != .transfers, let transfer = session.transfers.currentTransfer {
				Divider()
				TransferStrip(transfer: transfer, queuedCount: session.transfers.queuedCount) { model.show(.transfers, of: session) }
			}
		}
	}
}

private struct LostBanner: View {
	let session: Session

	var body: some View {
		HStack(spacing: 6) {
			switch session.status {
			case .reconnecting:
				Text("Connecting again…")
				Spacer()
				ProgressView()
					.controlSize(.small)
			case .waiting:
				Text("Connection lost.")
					.fontWeight(.semibold)
				Text("Connecting again in a moment.")
				Spacer()
				Button("Connect Now") { session.reconnect() }
			case .lost, .connected:
				Text("Connection lost.")
					.fontWeight(.semibold)
				Text("You can still read and copy the chat.")
				Spacer()
				Button("Connect Again") { session.reconnect() }
					.buttonStyle(.borderedProminent)
			}
		}
		.padding(.horizontal, 16)
		.frame(height: 48)
		.background(.yellow.opacity(0.2))
		.accessibilityElement(children: .contain)
	}
}

private struct InvitationBanner: View {
	let session: Session
	let invitation: Session.Invitation

	var body: some View {
		HStack(spacing: 8) {
			AvatarView(nick: invitation.person.nick, icon: invitation.person.icon, size: 28)
			Text("\(invitation.person.nick) invites you to a private chat.")
				.lineLimit(1)
			Spacer()
			Button("Decline") { session.decline(invitation) }
			Button("Ignore") { session.ignore(invitation) }
				.help("Closes the invitation without an answer")
			Button("Join") { session.accept(invitation) }
				.buttonStyle(.borderedProminent)
		}
		.padding(.horizontal, 16)
		.frame(height: 48)
		.background(.tint.opacity(0.1))
		.accessibilityElement(children: .contain)
	}
}
