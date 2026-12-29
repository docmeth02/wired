import SwiftUI

/// The boards of a server, and the topics of one of them or a single topic.
struct BoardsView: View {
	let model: AppModel
	let session: Session
	let boards: Boards

	var body: some View {
		SplitPage(settings: model.settings, pane: .boards, edge: .leading) {
			VStack(spacing: 0) {
				ForEach(boards.lostDrafts) { draft in
					LostDraftView(boards: boards, draft: draft)
					Divider()
				}

				content
					.frame(maxWidth: .infinity, maxHeight: .infinity)
			}
		} side: {
			BoardList(model: model, session: session, boards: boards)
		}
		.navigationSubtitle(subtitle)
		.toolbar {
			ToolbarItemGroup {
				if let board = boards.selectedBoard, board.board.canStartTopics {
					Button("New Topic…", systemImage: "square.and.pencil") { model.sheet = .newTopic(session, board) }
						.labelStyle(.titleAndIcon)
						.disabled(!session.isConnected)
				}

				Menu("More", systemImage: "ellipsis") {
					Button("Reload", action: boards.reload)

					if let board = boards.selectedBoard {
						MarkAsReadButton(boards: boards, board: board)
					}

					if boards.canManage {
						Divider()
						NewBoardButton(model: model, session: session)

						if let board = boards.selectedBoard {
							ManageBoardButtons(model: model, session: session, boards: boards, board: board)
						}
					}
				}
				.menuIndicator(.hidden)
				.accessibilityLabel("More")
				.disabled(!session.isConnected)
			}
		}
	}

	@ViewBuilder
	private var content: some View {
		if let closedBoard = boards.closedBoard {
			ClosedBoardView(closedBoard: closedBoard)
		} else if let board = boards.selectedBoard {
			if let topic = board.selectedTopic {
				BoardTopicView(model: model, session: session, boards: boards, board: board, topic: topic)
					.id(topic.id)
			} else if let id = board.selection {
				DeletedTopicView(boards: boards, draft: boards.replyDrafts[id], pictures: boards.pictures(ofTopic: id))
			} else {
				TopicList(model: model, session: session, boards: boards, board: board)
					.id(board.id)
			}
		} else if boards.isLoaded {
			ContentUnavailableView {
				Label(boards.boards.isEmpty ? "No Boards" : "Choose a Board", systemImage: "text.bubble")
			} description: {
				if boards.boards.isEmpty, boards.canManage {
					Text("Choose New Board to create the first one.")
				}
			} actions: {
				if boards.boards.isEmpty, boards.canManage {
					NewBoardButton(model: model, session: session)
				}
			}
		} else {
			LoadingPart(boards: boards, isLoading: session.isConnected)
		}
	}

	private var subtitle: String {
		guard let board = boards.selectedBoard?.board else { return "" }

		return [board.name, String(localized: "\(board.topicCount) topics")].joinedPhrases
	}
}

/// What is still to come, or why it doesn't.
struct LoadingPart: View {
	let boards: Boards
	var isLoading = true

	var body: some View {
		if let failure = boards.failure {
			VStack(spacing: 8) {
				Text(failure)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
				Button("Try Again", action: boards.reload)
			}
			.padding(20)
		} else if isLoading {
			LoadingView()
				.controlSize(.small)
		}
	}
}

private struct MarkAsReadButton: View {
	let boards: Boards
	let board: BoardContents

	var body: some View {
		Button("Mark Board as Read") { boards.markAsRead(board) }
			.disabled(board.unreadCount == 0)
	}
}

struct NewBoardButton: View {
	let model: AppModel
	let session: Session

	var body: some View {
		Button("New Board…") { model.sheet = .board(session, nil) }
	}
}

private struct ManageBoardButtons: View {
	let model: AppModel
	let session: Session
	let boards: Boards
	let board: BoardContents

	var body: some View {
		Button("Edit Board…") { model.sheet = .board(session, board) }
		Button("Move Up") { boards.move(board, by: -1) }
			.disabled(!boards.canMove(board, by: -1))
		Button("Move Down") { boards.move(board, by: 1) }
			.disabled(!boards.canMove(board, by: 1))
		Divider()
		Button("Delete Board…", role: .destructive) { model.question = .deleteBoard(board, session) }
			.disabled(board.board.isNews)
			.help(board.board.isNews ? String(localized: "The board with the news can't be deleted. Remove the link to the news first.") : "")
	}
}

private struct BoardList: View {
	let model: AppModel
	let session: Session
	let boards: Boards

	var body: some View {
		let selection = Binding(get: { [weak boards] in boards?.selection }, set: { [weak boards] id in
			// A click below the boards changes nothing.
			if let id {
				boards?.select(id)
			}
		})

		List(selection: selection) {
			ForEach(boards.boards) { board in
				BoardRow(boards: boards, contents: board)
					.listRowSeparator(.hidden)
					.typeSelectEquivalent(Text(verbatim: board.board.name))
			}
			.onMove(perform: boards.canManage ? { boards.move(from: $0, to: $1) } : nil)
		}
		.listStyle(.inset)
		.accessibilityLabel("Boards")
		.focusedOnOpening(boards.selectedBoard?.selection == nil)
		.contextMenu(forSelectionType: BoardContents.ID.self) { ids in
			if let board = ids.first.flatMap({ boards.board($0) }) {
				MarkAsReadButton(boards: boards, board: board)

				if boards.canManage {
					Divider()
					ManageBoardButtons(model: model, session: session, boards: boards, board: board)
				}
			}
		}
	}
}

private struct BoardRow: View {
	let boards: Boards
	let contents: BoardContents

	var body: some View {
		let board = contents.board
		let unreadCount = boards.unreadCount(of: contents)

		HStack(spacing: 8) {
			Image(systemName: board.symbol)
				.foregroundStyle(.secondary)
				.frame(width: 20)
				.accessibilityHidden(true)

			Text(board.name)
				.fontWeight(unreadCount > 0 ? .semibold : .regular)
				.lineLimit(1)

			if board.isClosed {
				Image(systemName: "lock")
					.font(.caption)
					.foregroundStyle(.secondary)
					.accessibilityLabel("Closed")
			}

			Spacer(minLength: 0)

			if unreadCount > 0 {
				CountBadge(count: unreadCount)
					.accessibilityLabel("\(unreadCount) unread")
			}
		}
		.padding(.vertical, 5)
		.help(board.about)
		.accessibilityElement(children: .combine)
	}
}

extension Board {
	var symbol: String {
		isNews ? "newspaper" : isBulletin ? "megaphone" : "text.bubble"
	}
}

/// The topics of a board, those with the latest activity first.
private struct TopicList: View {
	let model: AppModel
	let session: Session
	let boards: Boards
	let board: BoardContents

	/// The topic that the keys have reached.
	@State private var highlighted: BoardTopic.ID?

	var body: some View {
		let topics = boards.topics(of: board)

		VStack(spacing: 0) {
			if !board.board.about.isEmpty {
				Text(board.board.about)
					.foregroundStyle(.secondary)
					.lineLimit(3)
					.help(board.board.about)
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding(.horizontal, 24)
					.padding(.vertical, 12)
				Divider()
			}

			List(selection: Self.selection($highlighted, in: boards)) {
				ForEach(topics) { topic in
					TopicRow(session: session, topic: topic)
						.typeSelectEquivalent(Text(verbatim: topic.title))
				}

				if board.canLoadMore || board.start == nil && !topics.isEmpty {
					LoadingPart(boards: boards)
						.frame(maxWidth: .infinity)
						.listRowSeparator(.hidden)
						.selectionDisabled()
						.onAppear(perform: boards.loadMoreTopics)
				}
			}
			.listStyle(.inset)
			.accessibilityLabel("Topics")
			.contextMenu(forSelectionType: BoardTopic.ID.self) { ids in
				if let topic = ids.first.flatMap({ board.topic($0) }) {
					Button("Open") { boards.selectTopic(topic.id) }
					Button("Mark as Read") { boards.markAsRead(topic) }
						.disabled(topic.unreadCount == 0)

					if boards.canDelete(topic.first) || boards.canDeleteAll(topic) {
						Divider()
						DeleteButtons(model: model, session: session, boards: boards, topic: topic, entry: topic.first)
					}
				}
			} primaryAction: { ids in
				boards.selectTopic(ids.first)
			}
			.overlay {
				if topics.isEmpty {
					if board.start == nil {
						LoadingPart(boards: boards, isLoading: session.isConnected)
					} else if !board.canLoadMore {
						ContentUnavailableView("No Topics", systemImage: board.board.symbol,
							description: board.board.canStartTopics ? Text("Choose New Topic to begin the first one.") : nil)
					}
				}
			}
		}
	}

	/// A click opens a topic, but the arrow keys only move through the list.
	private static func selection(_ highlighted: Binding<BoardTopic.ID?>, in boards: Boards) -> Binding<BoardTopic.ID?> {
		Binding(get: { highlighted.wrappedValue }, set: { [weak boards] id in
			highlighted.wrappedValue = id

			if id != nil, NSApp.currentEvent.map({ [.leftMouseDown, .leftMouseUp].contains($0.type) && $0.modifierFlags.isDisjoint(with: [.control, .command]) }) == true {
				boards?.selectTopic(id)
			}
		})
	}
}

private struct TopicRow: View {
	let session: Session
	let topic: BoardTopic

	var body: some View {
		HStack(spacing: 12) {
			AvatarView(nick: topic.first.isDeleted ? "–" : topic.first.nick, icon: session.icon(of: topic.first), size: 32)

			VStack(alignment: .leading, spacing: 2) {
				Text(topic.title)
					.font(.system(size: 14, weight: topic.unreadCount > 0 ? .semibold : .regular))
					.foregroundStyle(topic.first.isDeleted ? .secondary : .primary)

				Text([topic.first.nick, topic.first.date.relativeDescription(in: topic.first.nick.isEmpty ? .standalone : .middleOfSentence)].filter { !$0.isEmpty }.joinedPhrases)
					.font(.callout)
					.foregroundStyle(.secondary)

				if let reply = topic.latestReply {
					Text("Latest reply: \(reply.nick), \(reply.date.relativeDescription(in: .middleOfSentence))")
						.font(.callout)
						.foregroundStyle(.secondary)
				}
			}
			.lineLimit(1)

			Spacer(minLength: 0)

			if topic.state.replyCount > 0 {
				Label {
					Text(topic.state.replyCount, format: .number)
						.monospacedDigit()
				} icon: {
					Image(systemName: "arrowshape.turn.up.left")
				}
				.font(.callout)
				.foregroundStyle(.secondary)
				.accessibilityElement(children: .ignore)
				.accessibilityLabel("\(topic.state.replyCount) replies")
			}

			if topic.unreadCount > 0 {
				CountBadge(count: topic.unreadCount)
					.accessibilityLabel("\(topic.unreadCount) unread")
			}
		}
		.padding(.vertical, 7)
		.padding(.horizontal, 6)
		// Below the text, and not only below the numbers.
		.alignmentGuide(.listRowSeparatorLeading) { _ in 50 }
		.contentShape(.rect)
		.accessibilityElement(children: .combine)
	}
}

/// Says that there is unsent text for something that is gone.
private struct LostDraftView: View {
	let boards: Boards
	let draft: Boards.LostDraft

	var body: some View {
		HStack(spacing: 12) {
			Label("“\(draft.name)” Is Gone", systemImage: "text.bubble")
				.lineLimit(1)

			Spacer(minLength: 0)

			CopyDraftButton(draft: draft.text, pictures: draft.pictures)
			Button("Close", systemImage: "xmark") { boards.dismiss(draft) }
				.labelStyle(.iconOnly)
				.buttonStyle(.plain)
				.foregroundStyle(.secondary)
				.help("Close")
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 8)
	}
}

/// What takes the place of a board that the user can't read any more.
private struct ClosedBoardView: View {
	let closedBoard: Boards.ClosedBoard

	var body: some View {
		ContentUnavailableView {
			Label("“\(closedBoard.name)” Is Gone", systemImage: "text.bubble")
		} description: {
			Text("The board was deleted, or you may not read it any more.")
		} actions: {
			CopyDraftButton(draft: closedBoard.draft, pictures: closedBoard.pictures)
		}
	}
}

private struct DeletedTopicView: View {
	let boards: Boards
	let draft: FormattedText?
	let pictures: [PictureDraft]

	var body: some View {
		ContentUnavailableView {
			Label("This Topic Was Deleted", systemImage: "trash")
		} actions: {
			Button("Show Topics") { boards.selectTopic(nil) }
			CopyDraftButton(draft: draft?.string ?? "", pictures: pictures)
		}
	}
}

/// Saves what was typed and chosen for something that is gone.
private struct CopyDraftButton: View {
	let draft: String
	let pictures: [PictureDraft]

	var body: some View {
		if !draft.isEmpty {
			Button("Copy My Text") { copy([draft]) }
				.help("Copies what you have typed there and not sent")
		}

		CopyPicturesButton(drafts: pictures)
	}
}

/// Deletes an entry, or a topic with its replies.
struct DeleteButtons: View {
	let model: AppModel
	let session: Session
	let boards: Boards
	let topic: BoardTopic
	let entry: StoredEntry

	var body: some View {
		if boards.canDelete(entry) {
			Button("Delete…", role: .destructive) { model.question = .deleteEntry(entry, replyCount: nil, session) }
		}

		if entry.id == topic.id, boards.canDeleteAll(topic) {
			Button("Delete Topic with Replies…", role: .destructive) {
				model.question = .deleteEntry(entry, replyCount: topic.state.replyCount, session)
			}
		}
	}
}

extension Session {
	/// The picture of an author, if it is certain whose it is.
	func icon(of entry: StoredEntry) -> Icon? {
		entry.isMember == true ? icon(ofLogin: entry.login) : nil
	}
}
