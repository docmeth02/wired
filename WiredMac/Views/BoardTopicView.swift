import SwiftUI

/// A topic on a board with its replies, and the field for a new one.
struct BoardTopicView: View {
	/// What the view can scroll to.
	private enum Mark: Hashable {
		case entry(EntryID)
		case unreadLine
		case end
	}

	let model: AppModel
	let session: Session
	let boards: Boards
	let board: BoardContents
	let topic: BoardTopic

	/// Whether the user sees the end, where new replies appear.
	@State private var isAtEnd = false
	/// The first reply when the user has asked for earlier ones.
	@State private var previousFirst: EntryID?

	var body: some View {
		// Rows that are made later would not follow it.
		let firstUnreadID = topic.firstUnreadID

		VStack(spacing: 0) {
			header
			Divider()

			ScrollViewReader { proxy in
				ScrollView {
					LazyVStack(alignment: .leading, spacing: 0) {
						row(topic.first) { proxy.scrollTo($0, anchor: .center) }
						earlierReplies

						ForEach(topic.replies.filter { !boards.isIgnored($0) }) { entry in
							if entry.id == firstUnreadID {
								UnreadLine()
									.id(Mark.unreadLine)
							} else {
								Divider()
							}

							row(entry) { proxy.scrollTo($0, anchor: .center) }
						}

						Color.clear
							.frame(height: 1)
							.id(Mark.end)
							.onAppear { isAtEnd = true }
							.onDisappear { isAtEnd = false }
					}
					.padding(.horizontal, 24)
					.padding(.vertical, 8)
				}
				.focusable()
				.focusEffectDisabled()
				.focusedOnOpening(!board.board.canReply)
				.accessibilityLabel(topic.title)
				.onChange(of: topic.isOpening, initial: true) { _, isOpening in
					if !isOpening {
						showOpeningPlace(with: proxy)
					}
				}
				.onChange(of: topic.replies.last?.id) { _, last in
					if !topic.isOpening, let last, isAtEnd || topic.entry(last).map(boards.isOwn) == true {
						withAnimation { proxy.scrollTo(Mark.end, anchor: .bottom) }
					}
				}
				.onChange(of: topic.replies.first?.id) {
					if let previousFirst {
						self.previousFirst = nil
						proxy.scrollTo(Mark.entry(previousFirst), anchor: .top)
					}
				}
			}

			if board.board.canReply {
				Divider()
				ReplyField(session: session, boards: boards, topic: topic)
			}
		}
	}

	private var header: some View {
		HStack(spacing: 10) {
			Button { boards.selectTopic(nil) } label: {
				Label(board.board.name, systemImage: "chevron.left")
					.lineLimit(1)
			}
			.help("Back to the topics of this board")
			.keyboardShortcut("[", modifiers: .command)

			Text(topic.title)
				.font(.headline)
				.lineLimit(1)
				.help(topic.title)
				.accessibilityAddTraits(.isHeader)
				.frame(maxWidth: .infinity, alignment: .leading)

			if topic.state.replyCount > 0 {
				Text("\(topic.state.replyCount) replies")
					.font(.callout)
					.foregroundStyle(.secondary)
					.fixedSize()
			}
		}
		.padding(.horizontal, 16)
		.frame(height: 44)
	}

	@ViewBuilder
	private var earlierReplies: some View {
		if topic.start == nil || topic.wantsMore || topic.isOpening {
			LoadingPart(boards: boards, isLoading: session.isConnected)
				.frame(maxWidth: .infinity)
				.padding(.vertical, 12)
		} else if topic.canLoadMore {
			Divider()
			Button("Show Earlier Replies (\(topic.earlierCount))") {
				previousFirst = topic.replies.first?.id
				boards.loadMoreReplies()
			}
			.buttonStyle(.link)
			.frame(maxWidth: .infinity)
			.padding(.vertical, 12)
			.disabled(!session.isConnected)
		}
	}

	private func row(_ entry: StoredEntry, scroll: @escaping (Mark) -> Void) -> some View {
		EntryRow(model: model, session: session, boards: boards, board: board, topic: topic, entry: entry) { scroll(.entry($0)) }
			.id(Mark.entry(entry.id))
			.onAppear { boards.setVisible(true, entry.id, in: topic) }
			.onDisappear { boards.setVisible(false, entry.id, in: topic) }
	}

	/// Begins where the user has stopped reading, or at the end if everything was read.
	private func showOpeningPlace(with proxy: ScrollViewProxy) {
		if let unread = topic.firstUnreadID {
			if unread != topic.id {
				proxy.scrollTo(Mark.unreadLine, anchor: .top)
			}
		} else if !topic.replies.isEmpty {
			proxy.scrollTo(Mark.end, anchor: .bottom)
		}
	}
}

/// The line above the first entry that is new for the user.
private struct UnreadLine: View {
	var body: some View {
		HStack(spacing: 8) {
			line
			Text("New")
				.font(.caption.weight(.semibold))
				.foregroundStyle(.tint)
			line
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel("New replies")
		.accessibilityAddTraits(.isHeader)
	}

	private var line: some View {
		Rectangle()
			.fill(.tint)
			.frame(height: 1)
	}
}

private struct EntryRow: View {
	private static let maximumQuoteLength = 120

	let model: AppModel
	let session: Session
	let boards: Boards
	let board: BoardContents
	let topic: BoardTopic
	let entry: StoredEntry
	let showEntry: (EntryID) -> Void

	var body: some View {
		HStack(alignment: .top, spacing: 14) {
			if entry.isDeleted {
				Text("This entry was deleted")
					.foregroundStyle(.secondary)
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding(.leading, 46)
			} else {
				AvatarView(nick: entry.nick, icon: session.icon(of: entry), size: 32)

				VStack(alignment: .leading, spacing: 4) {
					heading
					context

					LinkedText(text: entry.text, backgroundColor: .textBackgroundColor)
						.chatText()
				}
				.frame(maxWidth: .infinity, alignment: .leading)
			}

			if hasActions {
				actions
			}
		}
		.padding(.vertical, 16)
		.contextMenu { menu }
		.accessibilityElement(children: .contain)
	}

	private var heading: some View {
		HStack(alignment: .firstTextBaseline, spacing: 7) {
			Text(entry.nick)
				.font(.system(size: 15, weight: .semibold))
				.foregroundStyle(Color(nsColor: Avatar.textColor(of: entry.nick)))
			Text(entry.date.relativeDescription)
				.font(.callout)
				.foregroundStyle(.secondary)

			if entry.isEdited {
				Text("(edited)")
					.font(.callout)
					.foregroundStyle(.secondary)
			}
		}
	}

	/// What the entry answers, unless that is the topic itself.
	@ViewBuilder
	private var context: some View {
		if let id = entry.answeredEntry, id != topic.id {
			if let answered = topic.entry(id), !answered.isDeleted, !boards.isIgnored(answered) {
				Button { showEntry(id) } label: {
					quote("\(answered.nick): \(answered.text.string.prefix(Self.maximumQuoteLength).split(whereSeparator: \.isNewline).joined(separator: " "))")
				}
				.buttonStyle(.plain)
				.help("Show the entry that this one answers")
			} else {
				quote(String(localized: "Answers an entry that is not shown"))
			}
		}
	}

	private func quote(_ text: String) -> some View {
		Label(text, systemImage: "arrowshape.turn.up.left")
			.font(.callout)
			.foregroundStyle(.secondary)
			.lineLimit(1)
	}

	private var canReply: Bool {
		session.isConnected && board.board.canReply
	}

	private var hasActions: Bool {
		canReply || boards.canDelete(entry) || entry.id == topic.id && boards.canDeleteAll(topic)
	}

	private var actions: some View {
		Menu("Actions", systemImage: "ellipsis") { menu }
			.labelStyle(.iconOnly)
			.menuStyle(.borderlessButton)
			.menuIndicator(.hidden)
			.fixedSize()
			.foregroundStyle(.secondary)
			.accessibilityLabel(entry.isDeleted ? Text("Actions") : Text("Actions for the entry of \(entry.nick)"))
	}

	@ViewBuilder
	private var menu: some View {
		if canReply {
			Button("Reply") { topic.answered = entry }
		}

		if !entry.isDeleted {
			Button("Copy") { copy([entry.text.string]) }
			LinkActions(text: entry.text)
		}

		if boards.canEdit(entry) {
			Button("Edit…") { model.sheet = .editedEntry(session, entry) }
		}

		if boards.canDelete(entry) || entry.id == topic.id && boards.canDeleteAll(topic) {
			Divider()
			DeleteButtons(model: model, session: session, boards: boards, topic: topic, entry: entry)
		}
	}
}

/// The field for a reply, and what it answers.
private struct ReplyField: View {
	let session: Session
	let boards: Boards
	let topic: BoardTopic

	var body: some View {
		VStack(spacing: 0) {
			if let answered = topic.answered {
				HStack(spacing: 6) {
					Label {
						Text(answered.isDeleted ? String(localized: "Reply to a deleted entry") : String(localized: "Reply to \(answered.nick)"))
							.fontWeight(.semibold)
						+ Text(verbatim: answered.isDeleted ? "" : "  " + answered.text.string.prefix(200).split(whereSeparator: \.isNewline).joined(separator: " "))
							.foregroundStyle(.secondary)
					} icon: {
						Image(systemName: "arrowshape.turn.up.left")
					}
					.lineLimit(1)

					Spacer(minLength: 0)

					Button("Cancel", systemImage: "xmark.circle.fill") { topic.answered = nil }
						.labelStyle(.iconOnly)
						.buttonStyle(.plain)
						.foregroundStyle(.secondary)
						.help("Answer the topic instead")
				}
				.padding(.horizontal, 16)
				.padding(.top, 10)
			}

			InputField(text: Binding(get: { draft }, set: { boards.setDraft($0, for: topic) }), prompt: prompt, note: session.formattingProblem(of: draft),
				takesFormatting: session.takesFormatting, editedID: topic.answered?.id) { key in
				switch key {
				case .send: boards.reply(to: topic)
				case .clear where topic.answered != nil: topic.answered = nil
				default: return false
				}

				return true
			}
			.disabled(boards.isReplying)
		}
	}

	private var draft: FormattedText {
		boards.replyDrafts[topic.id] ?? FormattedText()
	}

	private var prompt: String {
		session.isConnected ? String(localized: "Write a reply") : String(localized: "Not connected")
	}
}
