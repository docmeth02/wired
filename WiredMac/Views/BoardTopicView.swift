import SwiftUI

/// A topic on a board with its replies, and the field for a new one.
struct BoardTopicView: View {
	/// What the view can scroll to besides the entries, which have their numbers.
	private enum Mark: Hashable {
		case end
	}

	let model: AppModel
	let session: Session
	let boards: Boards
	let board: BoardContents
	let topic: BoardTopic

	/// Whether the topic shows the place where the user goes on reading.
	@State private var isOpened = false
	/// Whether the user sees the end, where new replies appear.
	@State private var isAtEnd = false
	/// The first reply when the user has asked for earlier ones.
	@State private var previousFirst: EntryID?

	var body: some View {
		// Rows that are made later would not follow it.
		let firstUnreadID = boards.firstUnreadID(in: topic)

		VStack(spacing: 0) {
			header
			Divider()

			ScrollViewReader { proxy in
				ScrollView {
					LazyVStack(alignment: .leading, spacing: 0) {
						row(topic.first, proxy)
							.id(topic.id)
						earlierReplies

						ForEach(boards.replies(to: topic)) { entry in
							VStack(alignment: .leading, spacing: 0) {
								if entry.id == firstUnreadID {
									UnreadLine()
								} else {
									Divider()
								}

								row(entry, proxy)
							}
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
				// What has just arrived is not in the list yet, and nothing could be scrolled to it.
				.onChange(of: topic.isOpening, initial: true) { _, isOpening in
					if !isOpening {
						Task {
							showOpeningPlace(with: proxy)
							isOpened = true
						}
					}
				}
				.onChange(of: topic.replies.last?.id) { _, last in
					if isOpened, let last, isAtEnd || topic.entry(last).map(boards.isOwn) == true {
						Task { proxy.scrollTo(Mark.end, anchor: .bottom) }
					}
				}
				.onChange(of: topic.replies.first?.id) {
					if let previousFirst {
						self.previousFirst = nil
						Task { proxy.scrollTo(previousFirst, anchor: .top) }
					}
				}
			}

			if board.board.canReply {
				Divider()
				ReplyField(session: session, boards: boards, board: board, topic: topic)
			}
		}
		.takesPictures(session, boards.pictures(for: topic), isOff: !board.board.canReply)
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
				previousFirst = boards.replies(to: topic).first?.id
				boards.loadMoreReplies()
			}
			.buttonStyle(.link)
			.frame(maxWidth: .infinity)
			.padding(.vertical, 12)
			.disabled(!session.isConnected)
		}
	}

	private func row(_ entry: StoredEntry, _ proxy: ScrollViewProxy) -> some View {
		EntryRow(model: model, session: session, boards: boards, board: board, topic: topic, entry: entry) { proxy.scrollTo($0, anchor: .center) }
			.onAppear { boards.setVisible(true, entry.id, in: topic) }
			.onDisappear { boards.setVisible(false, entry.id, in: topic) }
	}

	/// Begins where the user has stopped reading, or at the end if everything was read.
	private func showOpeningPlace(with proxy: ScrollViewProxy) {
		if let unread = boards.firstUnreadID(in: topic) {
			if unread != topic.id {
				proxy.scrollTo(unread, anchor: .top)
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

	@State private var isReactionPanelShown = false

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

					if !entry.text.isEmpty {
						LinkedText(text: entry.text, backgroundColor: .textBackgroundColor)
							.chatText()
					}

					if !entry.pictures.isEmpty {
						PictureList(session: session, pictures: entry.pictures, entry: entry.id)
							.padding(.top, 2)
					}

					if !entry.reactions.isEmpty {
						ReactionChips(session: session, entry: entry, isPanelShown: $isReactionPanelShown)
							.padding(.top, 4)
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
			}

			if session.canReact(to: entry.id) || isReactionPanelShown {
				Button("React", systemImage: "face.smiling") { isReactionPanelShown = true }
					.labelStyle(.iconOnly)
					.buttonStyle(.borderless)
					.foregroundStyle(.secondary)
					.help("React")
					.accessibilityLabel("React to the entry of \(entry.nick)")
					.popover(isPresented: $isReactionPanelShown, arrowEdge: .bottom) {
						ReactionPanel(session: session, number: entry.id) { wantsMore in
							isReactionPanelShown = false

							if wantsMore {
								pickEmoji()
							}
						}
					}
			}

			if hasActions {
				actions
			}
		}
		.padding(.vertical, 16)
		.contextMenu { menu }
		.accessibilityElement(children: .contain)
	}

	/// Lets the user choose any emoji, beside the pointer.
	private func pickEmoji() {
		guard let window = NSApp.mainWindow, let view = window.contentView else { return }

		let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)

		EmojiCatcher.pick(in: view, at: NSRect(x: point.x, y: point.y, width: 1, height: 1)) { [weak session, id = entry.id] in session?.react(with: $0, to: id) }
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
					quote("\(answered.nick): \(answered.words.beginning(Self.maximumQuoteLength))")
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

		if session.canReact(to: entry.id) {
			Menu("React") {
				ForEach(CommonEmoji.all(with: entry.reactions), id: \.self) { emoji in
					let reaction = entry.reactions.first { $0.emoji == emoji }

					Toggle(emoji, isOn: Binding(get: { reaction?.isOwn == true }, set: { [weak session, id = entry.id] _ in session?.react(with: emoji, to: id) }))
						.disabled(reaction == nil && !session.hasRoomForReaction(to: entry.id))
				}

				Button("More Emoji…", action: pickEmoji)
					.disabled(!session.hasRoomForReaction(to: entry.id))
			}
		}

		if session.hasReactions, !entry.reactions.isEmpty {
			Button("Show Reactions") { isReactionPanelShown = true }
		}

		if !entry.isDeleted {
			Button("Copy") { copy([entry.text.string]) }
			LinkActions(text: entry.text)
			ProfileButton(model: model, session: session, nick: entry.nick, login: entry.login, isMember: entry.isMember)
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
	let board: BoardContents
	let topic: BoardTopic

	var body: some View {
		VStack(spacing: 0) {
			if let answered = topic.answered {
				ReplyBar(title: answered.isDeleted ? String(localized: "Reply to a deleted entry") : String(localized: "Reply to \(answered.nick)"),
					text: answered.isDeleted ? "" : answered.words.beginning(200), help: "Answer the topic instead") { topic.answered = nil }
			}

			PictureComposer(session: session, draft: boards.pictures(for: topic), audience: board.board.isPublic ? .everybody : .readers) {
				InputField(text: Binding(get: { draft }, set: { boards.setDraft($0, for: topic) }), prompt: prompt, note: boards.isTooLong(draft) ? String(localized: "The text is too long.") : session.formattingProblem(of: draft),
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
	}

	private var draft: FormattedText {
		boards.replyDrafts[topic.id] ?? FormattedText()
	}

	private var prompt: String {
		session.isConnected ? String(localized: "Write a reply") : String(localized: "Not connected")
	}
}
