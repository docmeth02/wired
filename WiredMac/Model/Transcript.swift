import Foundation

/// What was said and what happened in a chat.
struct Transcript {
	struct Entry: Identifiable {
		enum Content: Equatable {
			case said(String, by: String)
			case action(String, by: String)
			case event(String)
			/// Somebody came, left or changed the nick or status. Several of these are close to each other.
			case presence(String)
		}

		let id: Int
		let date: Date
		let content: Content
		/// The user who said it, for the picture.
		let person: Person?
	}

	/// When there is more, the oldest entries are dropped.
	private static let maximumCharacters = 2_000_000
	private static let maximumEntries = 10_000

	private(set) var entries: ArraySlice<Entry> = []
	private var characterCount = 0
	private var nextID = 0

	mutating func append(_ content: Entry.Content, person: Person? = nil, date: Date = .now) {
		let entry = Entry(id: nextID, date: date, content: content, person: person)

		nextID += 1
		characterCount += entry.characterCount
		entries.append(entry)

		if characterCount > Self.maximumCharacters || entries.count > Self.maximumEntries {
			while characterCount > Self.maximumCharacters * 9 / 10 || entries.count > Self.maximumEntries * 9 / 10, entries.count > 1 {
				characterCount -= entries.removeFirst().characterCount
			}
		}
	}

	mutating func clear() {
		entries = []
		characterCount = 0
	}

	var plainText: String {
		entries.map { "[\($0.fullDate)] \($0.plainText)\n" }.joined()
	}
}

extension Transcript.Entry {
	var fullDate: String {
		date.fullDescription
	}

	var plainText: String {
		switch content {
		case .said(let text, let nick): "\(nick): \(text)"
		case .action(let text, let nick): "\(nick) \(text)"
		case .event(let text), .presence(let text): text
		}
	}

	fileprivate var characterCount: Int {
		plainText.utf16.count
	}
}
