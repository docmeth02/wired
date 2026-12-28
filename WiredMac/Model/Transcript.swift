import Foundation

/// What was said and what happened in a chat.
struct Transcript {
	struct Item {
		enum Content: Equatable {
			case said(FormattedText, by: String)
			case action(FormattedText, by: String)
			case event(FormattedText)
		}

		var content: Content
		/// The user who said it, for the picture.
		var person: Person?
		var date = Date.now
		/// The number under which the server has stored it. The order of the numbers is that of the items.
		var number: EntryID?
		/// Whether the user of this client can change it as its author.
		var isOwn = false
		var isEdited = false
		/// Whether it only keeps the place of something that was deleted.
		var isPlaceholder = false
		/// Whether the server has not stored it, unlike other lines of this chat.
		var isLeftOut = false
		var pictures: [Picture] = []
		var reactions: [Reaction] = []
		/// The number of the item that this one answers.
		var answeredNumber: EntryID?
		/// What is shown of that.
		fileprivate(set) var quote: Quote?

		/// Whether somebody else has said it.
		var isFromOthers: Bool {
			!isOwn && !isPlaceholder && content.nick != nil
		}

		/// Whether it is new for the user until it was read. Topics are not, as everybody gets the current one, nor is what
		/// the server doesn't store, as it doesn't count that either.
		var canBeUnread: Bool {
			isFromOthers && !isLeftOut
		}
	}

	/// What an item answers.
	enum Quote: Equatable {
		/// The beginning of a text, and who has said it unless that is a part of it.
		case text(String, by: String?, isOwn: Bool)
		case deleted
		/// It is further up, and can be loaded.
		case notLoaded
		/// It has expired, or the user may not see it.
		case missing

		private static let maximumLength = 200

		/// Whether the user can go to it.
		var canBeShown: Bool { self != .missing }

		init(_ item: Item) {
			self = item.isPlaceholder ? .deleted : .text(Item.text(item.content.text.string, with: item.pictures).beginning(Self.maximumLength), by: item.content.nick, isOwn: item.isOwn)
		}
	}

	/// An item with its place in the text.
	@dynamicMemberLookup
	struct Entry: Identifiable {
		let id: Int
		/// Counts the changes that can be seen.
		fileprivate(set) var revision = 0
		fileprivate(set) var item: Item

		subscript<Value>(dynamicMember path: KeyPath<Item, Value>) -> Value {
			item[keyPath: path]
		}
	}

	/// When there is more, the oldest entries are dropped.
	private static let maximumCharacters = 2_000_000
	private static let maximumEntries = 10_000

	private(set) var entries: ArraySlice<Entry> = []
	/// Counts all changes but new entries at the end.
	private(set) var revision = 0
	private var characterCount = 0
	private var nextID = 0
	private var numbers: Set<EntryID> = []
	/// From this number on, everything that the user can see is there.
	private var completeStart = EntryID.max

	/// Whether there is no room for older entries.
	var isFull: Bool {
		isOver(0.95)
	}

	/// The number of the oldest entry that has one.
	var firstNumber: EntryID? {
		entries.first { $0.number != nil }?.number
	}

	/// The number of the newest entry that has one.
	var lastNumber: EntryID? {
		entries.last { $0.number != nil }?.number
	}

	func contains(_ number: EntryID) -> Bool {
		numbers.contains(number)
	}

	mutating func append(_ content: Item.Content, person: Person? = nil, date: Date = .now) {
		append(Item(content: content, person: person, date: date))
	}

	mutating func append(_ item: Item) {
		var item = item

		item.quote = item.answeredNumber.map { number in quote(entries.last { $0.number == number }?.item, number) }
		entries.append(makeEntry(item))

		if isOver(1) {
			dropOldest(until: 0.9)
			updateQuotes()
		}
	}

	/// Adds items with numbers that are not there yet, in ascending order. Among entries without a number, the time counts.
	mutating func insert(_ items: [Item]) {
		var rest = items[...]
		var result: ArraySlice<Entry> = []
		var unnumbered: [Entry] = []

		func isNext(before number: EntryID) -> Bool {
			rest.first?.number.map { $0 < number } == true
		}

		func moveItems(before number: EntryID) {
			for entry in unnumbered {
				while isNext(before: number), let item = rest.first, item.date < entry.date {
					result.append(makeEntry(rest.removeFirst()))
				}

				result.append(entry)
			}

			while isNext(before: number) {
				result.append(makeEntry(rest.removeFirst()))
			}

			unnumbered = []
		}

		guard !items.isEmpty else { return }

		result.reserveCapacity(entries.count + items.count)

		for entry in entries {
			if let number = entry.number {
				moveItems(before: number)
				result.append(entry)
			} else {
				unnumbered.append(entry)
			}
		}

		moveItems(before: .max)
		entries = result
		revision += 1
		dropOldest(until: 1)
		updateQuotes()
	}

	/// Adds something that happened after an entry with this number and before the next one.
	mutating func insertEvent(_ text: FormattedText, after number: EntryID) {
		let index = entries.firstIndex { $0.number.map { $0 > number } == true } ?? entries.endIndex
		let date = index < entries.endIndex ? entries[index].date : .now

		entries.insert(makeEntry(Item(content: .event(text), date: date)), at: index)
		revision += 1
	}

	/// Makes the entries with numbers in the range the same as these items. Those that have come meanwhile are kept.
	mutating func update(_ range: Range<EntryID>, with items: [Item], keeping newNumbers: Set<EntryID>) {
		let known = Dictionary(items.compactMap { item in item.number.map { ($0, item) } }, uniquingKeysWith: { first, _ in first })

		remove { range.contains($0) && known[$0] == nil && !newNumbers.contains($0) }

		for index in entries.indices {
			if let item = entries[index].number.flatMap({ known[$0] }) {
				change(at: index, to: item)
			}
		}

		insert(items.filter { $0.number.map(contains) == false })
		updateQuotes()
	}

	/// Changes the entry with the number of the item, if it is there.
	mutating func change(_ item: Item) {
		if let number = item.number, contains(number), let index = entries.lastIndex(where: { $0.number == number }) {
			change(at: index, to: item)

			if isOver(1) {
				dropOldest(until: 0.9)
			}

			updateQuotes()
		}
	}

	/// Changes the reactions to an item, if it is there.
	mutating func changeReactions(_ change: ReactionChange, isOwn: Bool) {
		guard contains(change.entryID), let index = entries.lastIndex(where: { $0.number == change.entryID }), !entries[index].isPlaceholder else { return }

		var item = entries[index].item

		item.reactions.apply(change, isOwn: isOwn)
		self.change(at: index, to: item)
	}

	private mutating func change(at index: Int, to item: Item) {
		let old = entries[index].item
		var item = item

		// The same author stays the same person, also if the server only knows the login of a guest.
		if let nick = item.content.nick, nick == old.content.nick {
			item.person = old.person
			item.isOwn = item.isOwn || old.isOwn
		}

		item.quote = old.quote
		entries[index].item = item

		if (item.content, item.isEdited, item.date, item.answeredNumber, item.reactions) != (old.content, old.isEdited, old.date, old.answeredNumber, old.reactions)
			|| item.pictures != old.pictures {
			entries[index].revision += 1
			revision += 1
			characterCount += item.plainText.utf16.count - old.plainText.utf16.count
		}
	}

	/// Removes the entries whose number fulfils the condition.
	mutating func remove(where isObsolete: (EntryID) -> Bool) {
		let obsolete = numbers.filter(isObsolete)

		guard !obsolete.isEmpty else { return }

		entries.removeAll { entry in
			guard let number = entry.number, obsolete.contains(number) else { return false }

			characterCount -= entry.characterCount

			return true
		}
		numbers.subtract(obsolete)
		revision += 1
		updateQuotes()
	}

	/// Tells which part of the stored items is there, so that something that is missing in it doesn't exist.
	mutating func setCompleteStart(_ number: EntryID) {
		if number != completeStart {
			completeStart = number
			updateQuotes()
		}
	}

	/// Shows the present state of what was answered.
	private mutating func updateQuotes() {
		let answered = Set(entries.lazy.compactMap(\.item.answeredNumber))

		guard !answered.isEmpty else { return }

		var items: [EntryID: Item] = [:]

		for entry in entries {
			if let number = entry.item.number, answered.contains(number) {
				items[number] = entry.item
			}
		}

		for index in entries.indices {
			let quote = entries[index].item.answeredNumber.map { quote(items[$0], $0) }

			if quote != entries[index].item.quote {
				entries[index].item.quote = quote
				entries[index].revision += 1
				revision += 1
			}
		}
	}

	private func quote(_ item: Item?, _ number: EntryID) -> Quote {
		item.map(Quote.init) ?? (number < completeStart ? .notLoaded : .missing)
	}

	/// After another connection, a guest is somebody else for the server.
	mutating func disown() {
		for index in entries.indices where entries[index].isOwn {
			entries[index].item.isOwn = false
		}
	}

	mutating func clear() {
		entries = []
		revision += 1
		characterCount = 0
		numbers = []
	}

	private mutating func makeEntry(_ item: Item) -> Entry {
		let entry = Entry(id: nextID, item: item)

		nextID += 1
		characterCount += entry.characterCount

		if let number = item.number {
			numbers.insert(number)
		}

		return entry
	}

	private func isOver(_ share: Double) -> Bool {
		Double(characterCount) > Double(Self.maximumCharacters) * share || Double(entries.count) > Double(Self.maximumEntries) * share
	}

	private mutating func dropOldest(until share: Double) {
		while isOver(share), entries.count > 1 {
			let entry = entries.removeFirst()

			revision += 1
			characterCount -= entry.characterCount

			if let number = entry.number {
				numbers.remove(number)
			}
		}
	}

	var plainText: String {
		entries.map { "[\($0.fullDate)] \($0.plainText)\n" }.joined()
	}
}

extension Transcript.Item.Content {
	/// Who has said it.
	var nick: String? {
		switch self {
		case .said(_, let nick), .action(_, let nick): nick
		case .event: nil
		}
	}

	/// The words without the nick.
	var text: FormattedText {
		switch self {
		case .said(let text, _), .action(let text, _), .event(let text): text
		}
	}
}

extension Transcript.Item {
	/// What follows the text of an entry that was edited.
	static var editedMark: String { String(localized: "(edited)") }

	/// The text for those who can't see its formatting, for example in a file.
	var plainText: String {
		line(content.text.fallback)
	}

	/// The text as it is read out, without addresses that nobody can follow by ear.
	var spokenText: String {
		line(content.text.string)
	}

	/// Words that also tell which pictures belong to them.
	static func text(_ text: String, with pictures: [Picture]) -> String {
		([text].filter { !$0.isEmpty } + pictures.map(\.spokenName)).joined(separator: " ")
	}

	private func line(_ text: String) -> String {
		let text = Self.text(text, with: pictures)
		let mark = isEdited ? " \(Self.editedMark)" : ""

		return switch content {
		case .said(_, let nick): "\(nick): \(text)\(mark)"
		case .action(_, let nick): "\(nick) \(text)\(mark)"
		case .event: text
		}
	}
}

extension Transcript.Entry {
	var fullDate: String {
		item.date.fullDescription
	}

	fileprivate var characterCount: Int {
		item.plainText.utf16.count
	}
}

extension Picture {
	/// What stands for the picture where only text is possible. A neutral name would only say the same again.
	var spokenName: String {
		name == kind?.fileName(Kind.neutralName) ? String(localized: "[Picture]") : String(localized: "[Picture: \(name)]")
	}
}
