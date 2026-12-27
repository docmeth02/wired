import AppKit
import Observation

/// Those who have given the same emoji to an entry.
struct Reactors: Identifiable {
	var emoji: String
	var nicks: [String]

	var id: String { emoji }
}

extension Session {
	/// The loaded entry of the chat or a board with a number can be one that nobody can react to any more.
	private func hasEntry(_ number: EntryID) -> Bool {
		if let line = publicChat.transcript.entries.last(where: { $0.number == number }) {
			return hasChangeableLines(publicChat) && !line.isPlaceholder
		}

		return boards.entry(number).map { !$0.isDeleted } == true
	}

	func reactions(to number: EntryID) -> [Reaction] {
		publicChat.transcript.contains(number) ? publicChat.reactions(to: number) : boards.entry(number)?.reactions ?? []
	}

	/// Whether the server knows reactions, and the user may add some at all.
	var canReact: Bool {
		hasReactions && isMember && has(.react)
	}

	/// Whether the user can ask who has reacted.
	var hasReactions: Bool {
		isConnected && agreement?.has(.change, version: 2) == true
	}

	func canReact(to number: EntryID) -> Bool {
		canReact && hasEntry(number)
	}

	/// Whether there can be another emoji that nobody has given yet.
	func hasRoomForReaction(to number: EntryID) -> Bool {
		reactions(to: number).count < agreement?.parameters.reactionCount ?? 0
	}

	/// Gives an emoji to an entry, or takes it back.
	func react(with emoji: String, to number: EntryID) {
		let reaction = reactions(to: number).first { $0.emoji == emoji }

		guard canReact(to: number), Reaction.isValid(emoji), reaction != nil || hasRoomForReaction(to: number) else { return NSSound.beep() }

		// A second click before the answer would ask for the same again.
		guard openReactions.insert(ReactionTarget(number: number, emoji: emoji)).inserted else { return }

		Task {
			defer { openReactions.remove(ReactionTarget(number: number, emoji: emoji)) }

			do {
				try await perform([.react(number, emoji, isAdded: reaction?.isOwn != true)])
			} catch let error as ServerError where error.code == .contentRefused {
				show(TooManyReactions())
			} catch {
				if let error = error as? ServerError {
					show(error)
				}
			}
		}
	}
}

/// Who has reacted to an entry. The server is asked once, and what changes afterwards comes as messages.
@MainActor @Observable
final class ReactorList {
	/// More names are not listed.
	private static let maximumCount = 1000

	/// In the order of the first use of each emoji, or `nil` until they are known.
	var reactors: [Reactors]? {
		guard isLoaded else { return nil }

		return reactions.reduce(into: []) { result, reaction in
			if let index = result.firstIndex(where: { $0.emoji == reaction.emoji }) {
				result[index].nicks.append(reaction.nick)
			} else {
				result.append(Reactors(emoji: reaction.emoji, nicks: [reaction.nick]))
			}
		}
	}

	private var number: EntryID?
	private var reactions: [ReactionChange] = []
	private var isLoaded = false

	func load(_ number: EntryID, from session: Session) async throws {
		(self.number, reactions, isLoaded) = (number, [], false)
		session.reactorLists.add(self)

		if !session.reactions(to: number).isEmpty {
			try await session.perform([.reactions(number)])
		}

		isLoaded = true
	}

	/// The answer has the same messages as a change, and each of them is true when it comes.
	func receive(_ change: ReactionChange) {
		guard change.entryID == number else { return }

		let index = reactions.firstIndex { $0.emoji == change.emoji && $0.login == change.login }

		if !change.isAdded {
			index.map { _ = reactions.remove(at: $0) }
		} else if index == nil, reactions.count < Self.maximumCount {
			reactions.append(change)
		}
	}
}

/// The server says this in the same way as for a text that is too long. How many are possible is only known for all users together.
struct TooManyReactions: LocalizedError {
	var errorDescription: String? { String(localized: "Reaction Not Possible") }
	var failureReason: String? { String(localized: "The server doesn't take another emoji from you here. Take one of yours back first.") }
}

/// What a command for a reaction is about.
struct ReactionTarget: Hashable {
	var number: EntryID
	var emoji: String
}
