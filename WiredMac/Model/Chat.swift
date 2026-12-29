import Foundation
import Observation

/// The public chat or a private one.
@MainActor @Observable
final class Chat: Identifiable {
	static let publicID: ChatID = 1

	/// What was said by a user, who may not be known yet.
	struct Line {
		var userID: UserID
		var text: FormattedText
		var pictures: [Picture] = []
		var isAction = false
		/// Whether the user of this client has said it.
		var isOwn = false
		var date = Date.now
		/// The number under which the server has stored it.
		var number: EntryID?
		/// Whether the server stores this chat, but not this line.
		var isLeftOut = false
		var answeredNumber: EntryID?
	}

	/// What the next line answers.
	struct Answered: Equatable {
		let number: EntryID
		let quote: Transcript.Quote
	}

	/// Why something was not sent that answers a line or an entry.
	struct AnsweredIsGone: LocalizedError {
		var errorDescription: String? { String(localized: "What you want to answer doesn't exist any more.") }
		var failureReason: String? { String(localized: "If you send this again, it has no relation to that.") }
		/// Both in one text.
		var explanation: String { [errorDescription, failureReason].compactMap(\.self).joined(separator: " ") }
	}

	/// A line that is being changed in the field for new ones.
	struct Editing: Equatable {
		let number: EntryID
		/// The text before.
		let text: FormattedText
		/// Whether it can be without text, because its pictures stay.
		let hasPictures: Bool
		/// What was in the field.
		fileprivate var draft: FormattedText
	}

	/// What was said before the list of users is complete.
	private struct WaitingLines {
		private static let maximumLines = 1000
		private static let maximumCharacters = 200_000

		private(set) var lines: [Line] = []
		private var characterCount = 0

		mutating func append(_ line: Line) {
			characterCount += line.text.fallback.utf16.count

			if lines.count < Self.maximumLines, characterCount <= Self.maximumCharacters {
				lines.append(line)
			}
		}
	}

	let chatID: ChatID
	private(set) var transcript = Transcript()
	/// The users in the order in which they came.
	private(set) var people: [Person] = []
	private(set) var topic: Topic?
	/// A new topic that the server did not take.
	var topicDraft: FormattedText?
	private(set) var unreadCount = 0
	/// Whether the list of users has not come yet.
	private(set) var isLoading = true
	/// Whether nothing more can be said, because this private chat is over.
	private(set) var hasEnded = false
	/// The names in the title of a private chat that has ended.
	private var formerNames: String?

	/// What is typed but not sent.
	var draft = FormattedText() {
		didSet {
			if draft != oldValue {
				refusal = nil
			}
		}
	}

	/// The pictures that the user has chosen for the next line.
	let pictures = PictureDraft()

	/// Whether the server takes text with formatting here. Otherwise the draft can't have any.
	var takesFormatting = false {
		didSet {
			if !takesFormatting {
				draft = usable(draft)
			}
		}
	}

	/// Why the draft was not sent, until it changes.
	private(set) var refusal: String?

	/// The first line of others after the last one that the user has seen. It stays marked until the user has read the
	/// chat and goes away, or says something.
	private(set) var firstUnreadID: Transcript.Entry.ID?
	/// The lines of others below the visible part, if the user reads older text.
	private(set) var newLineCount = 0

	private(set) var editing: Editing?
	private(set) var answered: Answered?
	/// Whether an older line that the user wants to see is still being loaded.
	var isSearchingLine = false

	/// The line with the selection, if there is one.
	var selectedLineID: Transcript.Entry.ID?

	@ObservationIgnored var history = InputHistory()

	/// What the server has stored of this chat.
	@ObservationIgnored weak var archive: ChatArchive?

	/// The user who is selected in the list.
	var selection: UserID?

	/// The view of the text, which keeps its position and selection while another page is shown.
	@ObservationIgnored private(set) lazy var transcriptController = TranscriptController { [weak self] in
		if let self, newLineCount > 0 {
			newLineCount = 0
		}
	} didMove: { [weak self] in
		self?.archive?.viewChanged()
	} didSelect: { [weak self] id in
		if let self, selectedLineID != id {
			selectedLineID = id
		}
	} didOpenQuote: { [weak self] id in
		if let self, let number = transcript.entries.first(where: { $0.id == id })?.answeredNumber {
			showStoredLine(number)
		}
	}

	@ObservationIgnored var announcer = Announcer()

	/// Whether the user sees this chat.
	@ObservationIgnored var isShown = false {
		didSet {
			if isShown, unreadCount > 0 {
				unreadCount = 0
			} else if !isShown, oldValue, transcriptController.isAtEnd {
				firstUnreadID = nil
			}

			if isShown, !oldValue {
				archive?.viewChanged()
			}
		}
	}

	/// The users of the list that is not complete yet.
	@ObservationIgnored private var incoming: [Person] = []
	@ObservationIgnored private var waiting = WaitingLines()
	@ObservationIgnored private var userIDs: Set<UserID> = []
	@ObservationIgnored private let isIgnored: (Person) -> Bool

	init(_ chatID: ChatID, isIgnored: @escaping (Person) -> Bool) {
		self.chatID = chatID
		self.isIgnored = isIgnored
	}

	var selectedPerson: Person? {
		people.first { $0.id == selection }
	}

	var isPublic: Bool {
		chatID == Self.publicID
	}

	// MARK: - Users

	/// Forgets the users until there is a new list. The last topic can still be read.
	func removePeople() {
		people = []
		userIDs = []
		incoming = []
		waiting = WaitingLines()
		selection = nil
		isLoading = true
	}

	/// Adds a user from the list or one who has joined. Returns whether the user is new for those who see the list.
	@discardableResult
	func add(_ person: Person) -> Bool {
		guard userIDs.insert(person.id).inserted else { return false }

		if isLoading {
			incoming.append(person)
		} else {
			people.append(person)
		}

		return !isLoading
	}

	func finishLoading() {
		guard isLoading else { return }

		isLoading = false
		people = incoming
		incoming = []

		for line in waiting.lines {
			receive(line)
		}

		waiting = WaitingLines()
	}

	/// Removes a user. Returns whether the user was in the list.
	func remove(_ id: UserID) -> Bool {
		guard userIDs.remove(id) != nil else { return false }

		if isLoading {
			incoming.removeAll { $0.id == id }
		} else if let index = people.firstIndex(where: { $0.id == id }) {
			people.remove(at: index)

			if selection == id {
				selection = nil
			}

			return true
		}

		return false
	}

	func contains(_ person: Person) -> Bool {
		userIDs.contains(person.id)
	}

	/// The other users of a private chat. It is empty if there are none.
	func names(in session: Session) -> String {
		if let formerNames { return formerNames }

		let nicks = people.filter { !session.isOwn($0) }.map(\.nick)

		return nicks.formatted(.list(type: .and))
	}

	// MARK: - Text

	/// Adds what was said. Returns who has said it, if it can be seen at once.
	@discardableResult
	func receive(_ line: Line) -> Person? {
		guard !isLoading else {
			waiting.append(line)

			return nil
		}

		guard userIDs.contains(line.userID), let person = people.first(where: { $0.id == line.userID }), !isIgnored(person) else { return nil }

		addStoredLine(Transcript.Item(content: line.isAction ? .action(line.text, by: person.nick) : .said(line.text, by: person.nick),
			person: person, date: line.date, number: line.number, isOwn: line.isOwn, isLeftOut: line.isLeftOut, pictures: line.pictures, answeredNumber: line.answeredNumber))

		return person
	}

	/// Adds a new line, unless the server has already listed it.
	func addStoredLine(_ item: Transcript.Item) {
		if let number = item.number, let lastNumber = transcript.lastNumber, number <= lastNumber {
			// What was already listed was counted then.
			guard !transcript.contains(number) else { return }

			transcript.insert([item])
		} else {
			transcript.append(item)
		}

		if item.canBeUnread {
			markAsUnread(item.number.map { number in transcript.entries.last { $0.number == number } } ?? transcript.entries.last)

			if !isShown {
				unreadCount += 1
			}
		}

		if isShown, item.isFromOthers {
			announcer.add(item.spokenText)
		}
	}

	private func markAsUnread(_ entry: Transcript.Entry?) {
		let isAtEnd = transcriptController.isAtEnd

		if isShown ? !isAtEnd : unreadCount == 0, newLineCount == 0 {
			firstUnreadID = entry?.id
		}

		if !isAtEnd {
			newLineCount += 1
		}
	}

	/// Takes the draft to send it. Whoever answers has read the chat.
	func send(_ text: FormattedText) {
		history.append(text)
		draft = FormattedText()
		refusal = nil
		firstUnreadID = nil
		transcriptController.scrollToEnd()
	}

	/// Takes a draft away that the server has got only now. Meanwhile, the user can have gone on typing or begun to edit a line.
	func finishSending(_ sent: FormattedText) {
		let (current, currentEditing) = (draft, editing)

		send(usable(sent))

		if var editing = currentEditing {
			editing.draft = editing.draft.added(to: sent)
			(self.editing, draft) = (editing, current)
		} else {
			draft = current.added(to: sent)
		}
	}

	/// Brings back a text that the server has refused, before what was typed since then.
	func takeBack(_ text: FormattedText, because reason: String) {
		let text = usable(text)

		if editing != nil {
			editing?.draft.restore(text)
		} else if pictures.isSending {
			// What is just being sent goes away later, and has to stay the beginning until then.
			draft = draft.isEmpty ? text : draft + "\n" + text
		} else {
			draft.restore(text)
		}

		refusal = reason
		announcer.add(reason)
	}

	/// Leaves a text in the field that can't be sent.
	func refuse(_ text: FormattedText, because reason: String) {
		draft = text
		refusal = reason
		announcer.add(reason)
	}

	/// Says why the last line doesn't come into the field. Its text alone would look as if it was edited, and be sent again.
	func refuseEditing() {
		refuse(draft, because: history.hasPrevious ? String(localized: "Your last line can't be edited any more. Option-Up brings back what you have sent.") :
			String(localized: "Your last line can't be edited any more."))
	}

	/// Empties the field. The text can be brought back like one that was sent.
	func clearDraft() {
		history.keep(draft)
		draft = FormattedText()
	}

	/// Whether nothing in the field is new since it was sent.
	var hasOnlyHistory: Bool {
		draft.isEmpty || history.shown.map(usable) == draft
	}

	/// Shows what was typed before or after that. Returns whether there is something. An old text that was changed stays.
	func showHistory(isForward: Bool) -> Bool {
		guard history.shown == nil || hasOnlyHistory, let text = isForward ? history.next() : history.previous(current: draft) else { return false }

		draft = usable(text)

		return true
	}

	/// The text without formatting if the server doesn't take it, but then with the addresses of its links.
	private func usable(_ text: FormattedText) -> FormattedText {
		takesFormatting ? text : text.withoutFormatting
	}

	/// Adds something that happened.
	func note(_ text: String) {
		transcript.append(.event(FormattedText(text)))
	}

	func setTopic(_ topic: Topic?) {
		self.topic = topic
	}

	func clear() {
		archive?.clear()
		transcript.clear()
		answered = nil
		firstUnreadID = nil
	}

	// MARK: - Stored lines

	/// Makes the lines with these numbers those that the server has listed, except for new ones.
	func updateStoredLines(_ range: Range<EntryID>, with items: [Transcript.Item], keeping newNumbers: Set<EntryID>) {
		transcript.update(range, with: items, keeping: newNumbers)
		checkEditing()
	}

	func changeStoredLine(_ item: Transcript.Item) {
		if item.isPlaceholder, let number = item.number {
			forgetUnreadLine(number)
		}

		transcript.change(item)
		checkEditing()
	}

	func removeStoredLine(_ number: EntryID) {
		guard transcript.contains(number) else { return }

		forgetUnreadLine(number)
		transcript.remove { $0 == number }
		checkEditing()
	}

	/// The server has other data now.
	func removeAllStoredLines() {
		transcript.remove { _ in true }
		(firstUnreadID, newLineCount) = (nil, 0)
		setUnreadCount(0)
		checkEditing()
	}

	/// A line that is deleted is not unread any more.
	private func forgetUnreadLine(_ number: EntryID) {
		guard let firstUnreadID, let start = transcript.entries.firstIndex(where: { $0.id == firstUnreadID }) else { return }

		let lines = transcript.entries[start...].filter(\.canBeUnread)

		guard let index = lines.firstIndex(where: { $0.number == number }) else { return }

		if lines.count - index <= unreadCount {
			unreadCount -= 1
		}

		if lines.count - index <= newLineCount {
			newLineCount -= 1
		}

		if index == 0 {
			self.firstUnreadID = lines.dropFirst().first?.id
		}
	}

	func noteGap(_ text: String, after number: EntryID) {
		transcript.insertEvent(FormattedText(text), after: number)
	}

	func disownLines() {
		transcript.disown()
	}

	/// The number of lines that the server counts as unread.
	func setUnreadCount(_ count: Int) {
		unreadCount = isShown ? 0 : count
	}

	/// The user has read these lines with another client. `count` is how many the server counts after them, if not all of
	/// them are there. It also counts those of ignored users.
	func forgetUnreadLines(upTo number: EntryID, count: Int?) {
		setUnreadCount(count ?? unreadLines(after: number).count)

		if let id = firstUnreadID, let first = transcript.entries.first(where: { $0.id == id })?.number, first <= number {
			firstUnreadID = unreadLines(after: number).first?.id
		}
	}

	/// Shows the first line of others after the one with the number. `isComplete` tells whether all of them are there.
	func showUnreadLines(after number: EntryID, isComplete: Bool) {
		let lines = unreadLines(after: number)

		if isComplete {
			setUnreadCount(lines.count)
			firstUnreadID = lines.first?.id
		}

		guard let first = lines.first else { return }

		firstUnreadID = first.id

		if transcriptController.isAtEnd {
			newLineCount = lines.count
			transcriptController.open(at: first.id)
		}
	}

	private func unreadLines(after number: EntryID) -> ArraySlice<Transcript.Entry> {
		transcript.entries.filter { entry in entry.number.map { $0 > number } == true && entry.canBeUnread }[...]
	}

	/// The number of the last line that the user sees at least a part of.
	var lastVisibleNumber: EntryID? {
		guard let id = transcriptController.lastVisibleID, let index = transcript.entries.firstIndex(where: { $0.id == id }) else { return nil }

		return transcript.entries[...index].last { $0.number != nil }?.number
	}

	func isOwnLine(_ number: EntryID?) -> Bool {
		number != nil && transcript.entries.last { $0.number == number }?.isOwn == true
	}

	var selectedLine: Transcript.Entry? {
		transcript.entries.first { $0.id == selectedLineID }
	}

	// MARK: - Reactions

	func reactions(to number: EntryID) -> [Reaction] {
		transcript.entries.last { $0.number == number }?.reactions ?? []
	}

	func changeReactions(_ change: ReactionChange, isOwn: Bool) {
		transcript.changeReactions(change, isOwn: isOwn)
	}

	// MARK: - Replies

	/// Lets the next line answer this one.
	func answer(_ line: Transcript.Entry) {
		guard let number = line.number else { return }

		endEditing()
		answered = Answered(number: number, quote: Transcript.Quote(line.item))
	}

	func endAnswering() {
		answered = nil
	}

	/// Shows a line that another one answers, as soon as it is there.
	func showStoredLine(_ number: EntryID) {
		if let line = transcript.entries.last(where: { $0.number == number }) {
			transcriptController.reveal(line.id)
		} else {
			archive?.find(number)
		}
	}

	func setCompleteStart(_ number: EntryID) {
		transcript.setCompleteStart(number)
	}

	/// The answered line can have changed. One that was deleted can still be answered, unless nothing is left of it.
	private func checkAnswered() {
		if let answered {
			self.answered = transcript.entries.last { $0.number == answered.number }.map { Answered(number: answered.number, quote: Transcript.Quote($0.item)) }
		}
	}

	// MARK: - Editing

	/// Puts a line into the field. What was typed there comes back afterwards.
	func edit(_ line: Transcript.Entry) {
		guard let number = line.number else { return }

		endEditing()

		let text = usable(line.content.text)

		editing = Editing(number: number, text: text, hasPictures: !line.pictures.isEmpty, draft: draft)
		self.draft = text
		refusal = nil
	}

	/// Ends the editing. A text that was changed but not saved can be brought back like one that was sent.
	func endEditing(isSaved: Bool = false) {
		guard let editing else { return }

		if !isSaved, draft != editing.text, !draft.isEmpty {
			history.keep(draft)
		}

		self.editing = nil
		draft = editing.draft
	}

	/// The server has the new text of the line. `typed` is what was in the field then; if the user has changed it since, that is
	/// not saved yet, and the editing goes on.
	func finishEditing(savedAs text: FormattedText, typed: FormattedText) {
		if draft == typed {
			endEditing(isSaved: true)
		} else if let editing {
			self.editing = Editing(number: editing.number, text: text, hasPictures: editing.hasPictures, draft: editing.draft)
		}
	}

	/// A line that is gone can't be edited.
	private func checkEditing() {
		checkAnswered()

		if let editing, transcript.entries.last(where: { $0.number == editing.number })?.isPlaceholder != false {
			endEditing()
		}
	}

	func end(in session: Session) {
		guard !hasEnded else { return }

		formerNames = names(in: session)
		removePeople()
		hasEnded = true
		note(String(localized: "The private chat has ended"))
	}
}
