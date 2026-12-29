import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// A user who is dragged to a private chat.
struct DraggedPerson: Codable, Transferable {
	var session: Session.ID
	var user: UserID

	static var transferRepresentation: some TransferRepresentation {
		CodableRepresentation(contentType: UTType(exportedAs: "com.zanka.wired.user"))
			.visibility(.ownProcess)
	}
}

/// The users of a chat.
struct PeopleView: View {
	let model: AppModel
	let session: Session
	let chat: Chat

	var body: some View {
		if chat.people.isEmpty {
			Group {
				if chat.hasEnded {
					Text("The private chat has ended")
				} else if !session.isConnected {
					Text("Nobody is shown while you are not connected.")
				} else if chat.isLoading {
					LoadingView()
				} else {
					Text("Nobody is here.")
				}
			}
			.foregroundStyle(.secondary)
			.multilineTextAlignment(.center)
			.padding(20)
			.frame(maxWidth: .infinity, maxHeight: .infinity)
		} else {
			list
		}
	}

	private var list: some View {
		List(selection: Binding(in: chat, \.selection, none: nil)) {
			if chat.isPublic {
				section("Here", people: chat.people.filter { !$0.isIdle })
				section("Idle", people: chat.people.filter(\.isIdle))
			} else {
				ForEach(chat.people, content: row)

				Text("Choose Invite, or drag someone from the chat to this chat in the sidebar.")
					.font(.callout)
					.foregroundStyle(.secondary)
					.selectionDisabled()
			}
		}
		.listStyle(.inset)
		.accessibilityLabel("Users")
		.contextMenu(forSelectionType: UserID.self) { identifiers in
			if let person = person(in: identifiers) {
				PersonActions(model: model, session: session, person: person)
			}
		} primaryAction: { identifiers in
			if let person = person(in: identifiers), session.canWrite(to: person) {
				session.showConversation(with: person)
			}
		}
	}

	@ViewBuilder
	private func section(_ title: LocalizedStringKey, people: [Person]) -> some View {
		if !people.isEmpty {
			Section {
				ForEach(people, content: row)
			} header: {
				Text(title) + Text(verbatim: " · \(people.count)")
			}
		}
	}

	private func row(_ person: Person) -> some View {
		PersonRow(person: person, isOwn: session.isOwn(person))
			.listRowSeparator(.hidden)
			.typeSelectEquivalent(Text(person.nick))
			.draggable(DraggedPerson(session: session.id, user: person.id))
	}

	private func person(in identifiers: Set<UserID>) -> Person? {
		chat.people.first { identifiers.contains($0.id) }
	}
}

private struct PersonRow: View {
	let person: Person
	let isOwn: Bool

	var body: some View {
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

					if person.isAdmin {
						Image(systemName: "shield")
							.font(.system(size: 11))
							.foregroundStyle(.tint)
							.help("Administrator")
							.accessibilityLabel("Administrator")
					}
				}

				if !person.status.isEmpty {
					Text(person.status)
						.font(.callout)
						.foregroundStyle(.secondary)
						.help(person.status)
				}
			}
			.lineLimit(1)

			if let kind = person.kindDescription {
				Spacer(minLength: 0)

				// Apart from the nick, which could say the same.
				Text(kind)
					.font(.caption)
					.foregroundStyle(.secondary)
					.fixedSize()
			}
		}
		.padding(.vertical, 3)
		.accessibilityElement(children: .combine)
		.accessibilityValue(person.isIdle ? Text("person.idle") : Text(verbatim: ""))
	}
}

extension Person {
	/// Whether the user is a member or a guest, if the server tells it.
	var kindDescription: String? {
		isMember.map(Self.description)
	}

	nonisolated static func description(isMember: Bool) -> String {
		isMember ? String(localized: "Member") : String(localized: "Guest")
	}
}

/// What can be done with a user, for menus.
struct PersonActions: View {
	let model: AppModel
	let session: Session
	let person: Person
	var showsInfo = true

	var body: some View {
		Button("Send Message") { session.showConversation(with: person) }
			.disabled(!session.canWrite(to: person))
		Button("Start Private Chat") { session.startPrivateChat(with: person) }
			.disabled(!session.isConnected || session.isOwn(person))

		ProfileButton(model: model, session: session, nick: person.nick, login: person.login, isMember: person.isMember)

		if showsInfo {
			Button("Get Info") { session.inspect(person) }
				.disabled(!session.canInspect)
		}

		Divider()
		IgnoreButton(settings: model.settings, person: person)
			.disabled(session.isOwn(person))
		RemoveButtons(model: model, session: session, person: person)

		if session.accounts.canList {
			Button("Edit Account") {
				session.accounts.go(to: .select([AccountID(kind: .user, name: person.login)]))
				model.show(.accounts, of: session)
			}
		}
	}
}

/// Kicks or bans a user, if that is allowed.
struct RemoveButtons: View {
	let model: AppModel
	let session: Session
	let person: Person

	var body: some View {
		if session.canKick(person) {
			Button("Kick…") { model.sheet = .kick(person, session) }
		}

		if session.canBan(person) {
			Button("Ban…") { model.sheet = .ban(person, session) }
		}
	}
}

struct IgnoreButton: View {
	let settings: Settings
	let person: Person

	var body: some View {
		if settings.ignores(person) {
			Button("Stop Ignoring") { settings.stopIgnoring(person) }
		} else {
			Button("Ignore") { settings.ignore(person) }
		}
	}
}
