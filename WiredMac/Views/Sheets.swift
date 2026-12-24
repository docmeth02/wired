import SwiftUI

/// The sheet that the model asks for.
struct SheetView: View {
	let sheet: AppModel.Sheet

	var body: some View {
		switch sheet {
		case .serverInfo(let session): ServerInfoView(session: session)
		case .topic(let session, let chat): TopicView(session: session, chat: chat)
		case .newsPost(let session): NewsPostView(session: session, news: session.news)
		case .broadcast(let session): BroadcastView(session: session)
		case .newFolder(let session): NewFolderView(session: session)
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
					.lineLimit(1...5)
			} else {
				LinkedText(text: chat.topic?.text ?? "")
			}

			if let topic = chat.topic, !topic.nick.isEmpty {
				Text("Set by \(topic.nick), \(topic.date?.relativeDescription ?? "")")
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

	@FocusState private var isFocused
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text(title)
				.font(.headline)

			TextEditor(text: $text)
				.font(.system(size: 14))
				.focused($isFocused)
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
		.onAppear { isFocused = true }
	}
}
