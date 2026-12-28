import SwiftUI

/// The sheet that the model asks for.
struct SheetView: View {
	let model: AppModel
	let sheet: AppModel.Sheet

	var body: some View {
		content
			.modifier(LinkOpening())
			.environment(model.formatting)
	}

	@ViewBuilder
	private var content: some View {
		switch sheet {
		case .serverInfo(let session): ServerInfoView(session: session)
		case .topic(let session, let chat): TopicView(session: session, chat: chat)
		case .newsPost(let session): NewsPostView(session: session, news: session.news)
		case .newTopic(let session, let board): NewTopicView(session: session, board: board)
		case .editedEntry(let session, let entry): EditedEntryView(session: session, entry: entry)
		case .board(let session, let board): BoardEditorView(session: session, contents: board)
		case .broadcast(let session): BroadcastView(session: session)
		case .newFolder(let session, let folder): NewFolderView(session: session, folder: folder)
		case .kick(let person, let session): RemoveView(session: session, person: person, isBan: false)
		case .ban(let person, let session): RemoveView(session: session, person: person, isBan: true)
		case .registration(let registration): RegistrationView(model: model, registration: registration)
		case .profile(let session, let login, let nick): MemberProfileView(session: session, login: login, nick: nick)
		case .waiting(let applicant): WaitingView(model: model, applicant: applicant)
		case .password(let session): ChangePasswordView(session: session)
		case .page(let session): PageSysopView(session: session)
		case .newCodes(let session): NewCodesView(codes: session.codes)
		case .importSettings(let old): ImportView(model: model, old: old)
		case .newTracker(let address): NewTrackerView(model: model, address: address)
		}
	}
}

/// Shows the whole topic of a chat, and changes it if the user may do that.
private struct TopicView: View {
	let session: Session
	let chat: Chat

	@State private var text: FormattedText
	@Environment(\.dismiss) private var dismiss

	init(session: Session, chat: Chat) {
		self.session = session
		self.chat = chat
		text = chat.topicDraft ?? chat.topic?.text ?? ""
	}

	var body: some View {
		SheetFrame("Topic", width: .text) {
			if session.canSetTopic(of: chat) {
				if session.takesFormatting {
					InputField(text: $text, prompt: String(localized: "Topic"), note: session.formattingProblem(of: text), takesFormatting: true,
						lineFormats: [], insets: EdgeInsets()) { key in
						// The buttons of the sheet do this.
						guard case .send = key else { return false }

						setTopic()

						return true
					}
				} else {
					TextField("Topic", text: Binding(get: { text.string }, set: { text = FormattedText($0) }), axis: .vertical)
						.accessibilityLabel("Topic")
						.lineLimit(1...5)
						.focusedOnOpening()
				}
			} else {
				LinkedText(text: chat.topic?.text ?? "")
			}

			if let topic = chat.topic, !topic.nick.isEmpty {
				Text("Set by \(topic.nick), \(topic.date?.relativeDescription(in: .middleOfSentence) ?? "")")
					.font(.callout)
					.foregroundStyle(.secondary)
			}
		} buttons: {
			if session.canSetTopic(of: chat) {
				Button("Cancel", role: .cancel) {
					chat.topicDraft = nil
					dismiss()
				}
				.keyboardShortcut(.cancelAction)
				Button("Set Topic", action: setTopic)
					.keyboardShortcut(.defaultAction)
			} else {
				Button("Done") { dismiss() }
					.keyboardShortcut(.defaultAction)
			}
		}
	}

	private func setTopic() {
		guard session.formattingProblem(of: text) == nil else { return }

		session.setTopic(text, of: chat)
		dismiss()
	}
}

/// Asks for the message that everyone gets when a user is kicked or banned.
private struct RemoveView: View {
	let session: Session
	let person: Person
	let isBan: Bool

	@State private var message = ""
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		SheetFrame(isBan ? "Ban “\(person.nick)”" : "Kick “\(person.nick)”") {
			Text(isBan ? "The user is disconnected and can't come back for a while. Everyone can read the message." :
				"The user is disconnected, but can come back. Everyone can read the message.")
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)

			if isBan {
				Text("The ban is for the address, so it also hits everybody else who has the same one, for example in an office.")
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}

			TextField("Message", text: $message, prompt: Text("Message"))
				.accessibilityLabel("Message")
				.focusedOnOpening()
		} buttons: {
			Button("Cancel", role: .cancel) { dismiss() }
				.keyboardShortcut(.cancelAction)
			Button(isBan ? "Ban" : "Kick") {
				if isBan {
					session.ban(person, reason: message)
				} else {
					session.kick(person, reason: message)
				}

				dismiss()
			}
			.keyboardShortcut(.defaultAction)
			.disabled(!session.isConnected)
		}
	}
}

private struct NewsPostView: View {
	let session: Session
	@Bindable var news: News

	var body: some View {
		ComposeView(title: "Post News", action: "Post", canSend: session.isConnected, text: $news.draft) {
			session.postNews()
		}
	}
}

private struct BroadcastView: View {
	@Bindable var session: Session

	var body: some View {
		ComposeView(title: "Broadcast to Everyone", action: "Send", canSend: session.isConnected, text: $session.broadcastDraft) {
			session.broadcast()
		}
	}
}

private struct ComposeView: View {
	let title: LocalizedStringKey
	let action: LocalizedStringKey
	let canSend: Bool
	@Binding var text: String
	let send: () -> Void

	@Environment(\.dismiss) private var dismiss

	var body: some View {
		SheetFrame(title, width: .text) {
			TextEditor(text: $text)
				.font(.system(size: 14))
				.focusedOnOpening()
				.accessibilityLabel(title)
				.frame(height: 180)
				.overlay {
					RoundedRectangle(cornerRadius: 8)
						.strokeBorder(.separator)
				}
		} buttons: {
			Button("Cancel", role: .cancel) { dismiss() }
				.keyboardShortcut(.cancelAction)
			Button(action) {
				send()
				dismiss()
			}
			.keyboardShortcut(.return, modifiers: .command)
			.buttonStyle(.borderedProminent)
			.disabled(!canSend || text.isEmpty)
		}
	}
}
