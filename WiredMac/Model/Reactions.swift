import AppKit

/// Those who have given the same emoji to an entry.
struct Reactors: Identifiable {
	var emoji: String
	var nicks: [String]

	var id: String { emoji }
}

extension Session {
	/// More names are not listed.
	private static let maximumReactors = 1000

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
			} catch {
				if let error = error as? ServerError {
					show(error)
				}
			}
		}
	}

	/// Asks who has reacted to an entry, in the order of the first use of each emoji.
	func reactors(of number: EntryID) async throws -> [Reactors] {
		var changes: [ReactionChange] = []

		// What changes meanwhile comes between, and the list can already have it.
		try await perform([.reactions(number)]) { message in
			guard case .reactionChanged(let change) = message, change.entryID == number else { return }

			let index = changes.firstIndex { $0.emoji == change.emoji && $0.login == change.login }

			if !change.isAdded {
				index.map { _ = changes.remove(at: $0) }
			} else if index == nil, changes.count < Self.maximumReactors {
				changes.append(change)
			}
		}

		return changes.reduce(into: []) { result, change in
			if let index = result.firstIndex(where: { $0.emoji == change.emoji }) {
				result[index].nicks.append(change.nick)
			} else {
				result.append(Reactors(emoji: change.emoji, nicks: [change.nick]))
			}
		}
	}
}

/// What a command for a reaction is about.
struct ReactionTarget: Hashable {
	var number: EntryID
	var emoji: String
}
