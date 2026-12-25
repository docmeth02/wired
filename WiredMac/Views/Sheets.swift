import SwiftUI

/// The sheet that the model asks for.
struct SheetView: View {
	let model: AppModel
	let sheet: AppModel.Sheet

	var body: some View {
		switch sheet {
		case .serverInfo(let session): ServerInfoView(session: session)
		case .topic(let session, let chat): TopicView(session: session, chat: chat)
		case .newsPost(let session): NewsPostView(session: session, news: session.news)
		case .broadcast(let session): BroadcastView(session: session)
		case .newFolder(let session, let folder): NewFolderView(session: session, folder: folder)
		case .kick(let person, let session): RemoveView(session: session, person: person, isBan: false)
		case .ban(let person, let session): RemoveView(session: session, person: person, isBan: true)
		case .importSettings(let old): ImportView(model: model, old: old)
		case .newTracker(let address): NewTrackerView(model: model, address: address)
		}
	}
}

/// Shows the whole topic of a chat, and changes it if the user may do that.
private struct TopicView: View {
	let session: Session
	let chat: Chat

	@State private var text: String
	@Environment(\.dismiss) private var dismiss

	init(session: Session, chat: Chat) {
		self.session = session
		self.chat = chat
		text = chat.topic?.text ?? ""
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text("Topic")
				.font(.headline)

			if session.canSetTopic(of: chat) {
				TextField("Topic", text: $text, axis: .vertical)
					.accessibilityLabel("Topic")
					.lineLimit(1...5)
					.focusedOnOpening()
			} else {
				LinkedText(text: chat.topic?.text ?? "")
			}

			if let topic = chat.topic, !topic.nick.isEmpty {
				Text("Set by \(topic.nick), \(topic.date?.relativeDescription(in: .middleOfSentence) ?? "")")
					.font(.callout)
					.foregroundStyle(.secondary)
			}

			HStack {
				Spacer()

				if session.canSetTopic(of: chat) {
					Button("Cancel", role: .cancel) { dismiss() }
						.keyboardShortcut(.cancelAction)
					Button("Set Topic") {
						session.setTopic(text, of: chat)
						dismiss()
					}
					.keyboardShortcut(.defaultAction)
				} else {
					Button("Done") { dismiss() }
						.keyboardShortcut(.defaultAction)
				}
			}
		}
		.padding(20)
		.frame(width: 440)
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
		VStack(alignment: .leading, spacing: 12) {
			Text(isBan ? "Ban “\(person.nick)”" : "Kick “\(person.nick)”")
				.font(.headline)

			Text(isBan ? "The user is disconnected and can't come back for a while. Everyone can read the message." :
				"The user is disconnected, but can come back. Everyone can read the message.")
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)

			TextField("Message", text: $message, prompt: Text("Message"))
				.accessibilityLabel("Message")
				.focusedOnOpening()

			HStack {
				Spacer()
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
		.padding(20)
		.frame(width: 420)
	}
}

private struct NewsPostView: View {
	let session: Session
	@Bindable var news: News

	var body: some View {
		ComposeView(title: "Post News", action: "Post", canSend: session.isConnected, text: $news.draft) {
			session.post(news.draft)
		}
	}
}

private struct BroadcastView: View {
	let session: Session

	@State private var text = ""

	var body: some View {
		ComposeView(title: "Broadcast to Everyone", action: "Send", canSend: session.isConnected, text: $text) {
			session.broadcast(text)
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
		VStack(alignment: .leading, spacing: 12) {
			Text(title)
				.font(.headline)

			TextEditor(text: $text)
				.font(.system(size: 14))
				.focusedOnOpening()
				.accessibilityLabel(title)
				.frame(height: 180)
				.overlay {
					RoundedRectangle(cornerRadius: 4)
						.strokeBorder(.separator)
				}

			HStack {
				Spacer()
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
		.padding(20)
		.frame(width: 460)
	}
}
