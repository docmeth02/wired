import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import WiredMacKit

/// Pictures in windows that are not shown.
final class PictureViewTests: ViewTestCase {
	private static let agreement = "x1 draft=1 entries=1 pictures=1 rights=1"
	private static let parameters = "protocol=1.2 command=262144 text=65536 store=a history=600 latest=25 edit=900 pictures=4 picture-size=1000000"

	private static let privileges = "602 \(Array(repeating: "1", count: 18).joined(separator: "|"))|0|0|0|0|1"

	private func startScript() async throws -> (server: TestServer, session: Session) {
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: Self.agreement, parameters: Self.parameters)

		addTeardownBlock { work.cancel() }

		return (server, try await logIn("Alex", to: server, login: "admin"))
	}

	private func say(_ text: String, _ id: Int, pictures: [(id: Int, width: Int, height: Int)], from server: TestServer) throws {
		let pictures = pictures.map { "\($0.id)\u{1E}png\u{1E}100\u{1E}Harbor \($0.id).png\u{1E}\u{1E}\($0.width)\u{1E}\($0.height)" }.joined(separator: "\u{1D}")

		try server.send("300 1|9|\(text)|id=\(id)|time=2026-12-24T12:00:00+01:00|pictures=\(pictures)")
	}

	private func find<View: NSView>(_ type: View.Type, in view: NSView?) -> [View] {
		view.map { view in (view as? View).map { [$0] } ?? view.subviews.flatMap { find(type, in: $0) } } ?? []
	}

	private func size(_ width: Int, _ height: Int, in availableWidth: Double = .infinity) -> CGSize {
		PictureView.size(of: PictureDimensions(width: width, height: height), width: availableWidth)
	}

	func testSizes() {
		XCTAssertEqual(size(100, 80), CGSize(width: 100, height: 80))
		XCTAssertEqual(size(4000, 3000), CGSize(width: 360, height: 270))
		XCTAssertEqual(size(3000, 4000), CGSize(width: 210, height: 280))
		XCTAssertEqual(size(4000, 3000, in: 200), CGSize(width: 200, height: 150))
		XCTAssertEqual(size(1, 1), CGSize(width: 44, height: 44))
		XCTAssertEqual(size(16_000, 1), CGSize(width: 360, height: 44))
		// What is only claimed doesn't matter.
		XCTAssertEqual(size(0, 0).height, 100)
		XCTAssertEqual(size(100_000, 100_000).height, 100)
	}

	/// The line has its height before a picture is there, and only those that can be seen have a view.
	func testTranscript() async throws {
		let (server, session) = try await startScript()

		session.settings.pictureOptions.loading = .onClick

		for id in 1...30 {
			try say(id == 30 ? "" : "Line \(id)", id, pictures: [(100 + id, 600, 400), (200 + id, 50, 50)], from: server)
		}

		try await wait { session.publicChat.transcript.entries.last?.number == 30 }

		let window = openWindow(NSHostingView(rootView: ChatView(model: try makeModel(bookmarks: []), session: session, chat: session.publicChat)), width: 900, height: 700)

		try await wait { self.find(NSTextView.self, in: window.contentView).contains { ($0.textStorage?.length ?? 0) > 100 } }

		let textView = try XCTUnwrap(find(NSTextView.self, in: window.contentView).first { !$0.isEditable })

		func shown() -> [NSView] {
			textView.subviews.filter { $0.frame.width >= 44 && $0.frame.height >= 44 }
		}

		try await wait { shown().count >= 2 }

		let height = textView.frame.height
		let views = shown()

		XCTAssertLessThan(views.count, 12)
		XCTAssertGreaterThan(height, 30 * 240)
		XCTAssertTrue(views.contains { $0.frame.size == CGSize(width: 360, height: 240) }, "\(views.map(\.frame))")
		XCTAssertTrue(views.contains { $0.frame.size == CGSize(width: 50, height: 50) }, "\(views.map(\.frame))")
		// No two are at the same place.
		for (index, view) in views.enumerated() {
			XCTAssertFalse(views[..<index].contains { $0.frame.intersects(view.frame) }, "\(views.map(\.frame))")
		}

		// VoiceOver finds the picture, and not its place in the text as well.
		let elements = textView.accessibilityElements

		XCTAssertEqual(elements.last?.accessibilityName, "Picture Harbor 230.png")
		XCTAssertEqual(elements.last?.accessibilityText("accessibilityValue", .value), "Not loaded, 100 bytes · 50 × 50")
		XCTAssertEqual(elements.count, 60)

		// A picture comes, and nothing moves.
		let line = try XCTUnwrap(session.publicChat.transcript.entries.last), picture = line.pictures[0]

		session.pictures.add(picture, content: try await PictureDecoder.shared.decode(TestPicture.photo(.png, width: 600, height: 400)))
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(textView.frame.height, height)

		// The first line, and with it other pictures.
		textView.scroll(.zero)
		try await wait { !shown().contains { views.contains($0) } && shown().count >= 2 }

		// Nobody can see them any more.
		window.contentView = NSView()
		try await wait { shown().isEmpty }
	}

	/// Whatever a line has or lacks can be drawn, also a reply that is only a picture.
	func testLinesWithoutWords() {
		let picture = Picture(id: 31, kind: .png, size: 100, name: "Harbor.png", dimensions: PictureDimensions(width: 60, height: 40))
		let contents: [Transcript.Item.Content] = ["", "Look", "\n", "Look\nthere"].flatMap { (text: FormattedText) in [.said(text, by: "Noor"), .action(text, by: "Noor")] }
		// Nobody, somebody, a deleted line and one that is not there.
		let answers: [(number: EntryID?, isPlaceholder: Bool)] = [(nil, false), (1, false), (1, true), (99, false)]

		func look(isCompact: Bool, showsTimes: Bool) -> ChatLook {
			var look = ChatLook()

			(look.appearance.isCompact, look.options.showsTimes) = (isCompact, showsTimes)

			return look
		}

		for look in [look(isCompact: false, showsTimes: true), look(isCompact: true, showsTimes: false), look(isCompact: true, showsTimes: true)] {
			let style = TranscriptStyle(look)

			for content in contents {
				for (answer, isEdited, pictures) in answers.flatMap({ answer in [(answer, false, []), (answer, false, [picture]), (answer, true, [picture])] }) {
					var transcript = Transcript()

					transcript.append(Transcript.Item(content: .said("Before", by: "Noor"), number: 1, isPlaceholder: answer.isPlaceholder))
					transcript.append(Transcript.Item(content: content, number: 2, isEdited: isEdited, pictures: pictures, answeredNumber: answer.number))

					let entries = Array(transcript.entries)

					XCTAssertEqual(entries[1].quote == nil, answer.number == nil)

					for previous in [nil, entries[0]] {
						let text = style.text(for: entries[1], after: previous).text

						XCTAssertEqual(text.string.contains("\u{FFFC}"), !pictures.isEmpty)
						XCTAssertEqual(text.string.contains("\u{21A9}\u{FE0E}"), answer.number != nil)
					}

					XCTAssertTrue(style.text(forFile: entries[1]).string.hasSuffix("\n"))
				}
			}
		}

		var transcript = Transcript()

		transcript.append(.event(""))
		XCTAssertTrue(transcript.entries.allSatisfy { TranscriptStyle(ChatLook()).text(forFile: $0).string.hasSuffix("] \n") })
	}

	/// Such a reply also appears on boards and in messages, which have views of their own.
	func testRepliesWithoutWords() async throws {
		let (server, session) = try await startScript()

		session.settings.pictureOptions.loading = .onClick
		try server.send("300 1|9|Who has the map?|id=1|time=2026-12-24T12:00:00+01:00")
		try server.send("300 1|9||id=2|time=2026-12-24T12:00:00+01:00|reply=1|pictures=31\u{1E}png\u{1E}100\u{1E}Harbor.png\u{1E}\u{1E}60\u{1E}40")
		try server.send("302 1|8|0|0|0|Zoe|guest|127.0.0.1|||")
		try server.send("305 8||pictures=32\u{1E}png\u{1E}100\u{1E}Boats.png\u{1E}\u{1E}60\u{1E}40")
		try await wait { session.publicChat.transcript.lastNumber == 2 && session.messages.conversations.count == 1 }

		let model = try makeModel(bookmarks: []), window = openWindow(NSHostingView(rootView: ChatView(model: model, session: session, chat: session.publicChat)), width: 900, height: 600)

		try await wait { self.find(NSTextView.self, in: window.contentView).contains { $0.textStorage?.string.contains("\u{21A9}\u{FE0E}") == true } }
		session.messages.selection = session.messages.conversations[0].id
		window.contentView = NSHostingView(rootView: MessagesView(model: model, session: session, messages: session.messages))
		window.contentView?.layoutSubtreeIfNeeded()
		try await wait { !self.find(PromptTextView.self, in: window.contentView).isEmpty }
	}

	/// A photo that a camera has only marked as turned gets the place that it needs, as soon as that is known.
	func testTurnedPicture() async throws {
		let (server, session) = try await startScript(), chat = session.publicChat
		let content = try await PictureDecoder.shared.decode(TestPicture.photo(width: 300, height: 100, orientation: 6))
		let picture = Picture(id: 31, kind: .jpeg, size: 100, name: "", dimensions: content.file.dimensions)

		session.settings.pictureOptions.loading = .onClick
		try say("Look", 1, pictures: [(31, 300, 100)], from: server)
		try await wait { chat.transcript.entries.last?.number == 1 }

		let window = openWindow(NSHostingView(rootView: ChatView(model: try makeModel(bookmarks: []), session: session, chat: chat)), width: 900, height: 600)

		func size() -> CGSize? {
			find(NSTextView.self, in: window.contentView).first { !$0.isEditable }?.subviews.first { $0.frame.width >= 100 || $0.frame.height >= 100 }?.frame.size
		}

		try await wait { size() == CGSize(width: 300, height: 100) }
		session.pictures.add(picture, content: content)
		try await wait { size() == self.size(100, 300) }

		// It stays so when it is not in the memory any more, and in a new view.
		window.contentView = NSHostingView(rootView: ChatView(model: try makeModel(bookmarks: []), session: session, chat: chat))
		try await wait { size() == self.size(100, 300) }

		// The server can claim anything, but only that one difference counts.
		let other = Picture(id: 32, kind: .jpeg, size: 100, name: "", dimensions: PictureDimensions(width: 200, height: 200))

		session.pictures.add(other, content: content)
		XCTAssertEqual(session.pictures.picture(other, of: nil).dimensions, other.dimensions)
	}

	/// If the right is taken away while a topic is written, the user can still see the pictures and take them away.
	func testRightForTopic() async throws {
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: Self.agreement + " boards=1", parameters: Self.parameters) { command in
			command == "BOARDS" ? ["360 2|Boats|position=1|topics=0|unread=0|write=1|answer=1"] : []
		}

		addTeardownBlock { work.cancel() }

		let session = try await logIn("Alex", to: server, login: "admin"), boards = session.boards

		session.shownPage = .boards
		try await wait { boards.isLoaded && session.canSendPictures }

		let board = try XCTUnwrap(boards.board(2)), draft = boards.pictures(for: board)

		draft.add([.data(try TestPicture.photo(.png), name: "Harbor.png")], maximumCount: 1)
		try await wait { draft.items.count == 1 }

		showAllToAccessibility()

		let sheet = SheetView(model: try makeModel(bookmarks: []), sheet: .newTopic(session, board)).background(.background)
		let window = openWindow(NSHostingView(rootView: sheet), width: 600, height: 480)
		let refusal = "The server does not allow this picture."

		try await wait { window.accessibilityTexts.contains("New Topic") }
		XCTAssertFalse(window.accessibilityTexts.contains { $0.contains(refusal) })
		try server.send("\(Self.privileges)|effective=read-history")
		try await wait { !session.canSendPictures }

		let isSent = try await boards.post(in: board)

		XCTAssertFalse(isSent)
		try await wait { window.accessibilityTexts.contains { $0.contains(refusal) } }
		_ = try await drawImages(of: sheet, name: "topic-without-right", size: NSSize(width: 600, height: 480), into: nil)
	}

	/// A narrow window makes them smaller.
	func testNarrowTranscript() async throws {
		let (server, session) = try await startScript()

		try say("Look", 1, pictures: [(31, 4000, 3000)], from: server)
		try await wait { session.publicChat.transcript.entries.last?.number == 1 }

		let window = openWindow(NSHostingView(rootView: ChatView(model: try makeModel(bookmarks: []), session: session, chat: session.publicChat)), width: 420, height: 500)

		try await wait { self.find(NSTextView.self, in: window.contentView).contains { !$0.isEditable && !$0.subviews.isEmpty } }

		let textView = try XCTUnwrap(find(NSTextView.self, in: window.contentView).first { !$0.isEditable })

		try await wait { textView.subviews.contains { $0.frame.width > 44 } }

		for view in textView.subviews {
			XCTAssertLessThanOrEqual(view.frame.maxX, textView.bounds.width)
		}
	}

	/// What others can copy and hear of a line.
	func testWords() async throws {
		let (server, session) = try await startScript()

		try say("Look", 1, pictures: [(31, 40, 30)], from: server)
		try say("", 2, pictures: [(32, 40, 30)], from: server)
		try await wait { session.publicChat.transcript.entries.last?.number == 2 }

		let texts = session.publicChat.transcript.entries.suffix(2).map { Transcript.Item.text($0.content.text.string, with: $0.pictures) }

		XCTAssertEqual(texts, ["Look [Picture: Harbor 31.png]", "[Picture: Harbor 32.png]"])

		// A neutral name says nothing more. Another file can have a similar one.
		for (kind, name, words) in [(Picture.Kind.gif, "Picture.gif", "[Picture]"), (.jpeg, "Picture.jpg", "[Picture]"), (.png, "Picture.gif", "[Picture: Picture.gif]"),
			(.gif, "Picture 2.gif", "[Picture: Picture 2.gif]"), (.gif, "picture.gif", "[Picture: picture.gif]")] {
			let picture = Picture(id: 1, kind: kind, size: 1, name: name, dimensions: PictureDimensions(width: 40, height: 30))
			var transcript = Transcript()
			let person = Person(nick: "Mira", login: "mira", isMember: true)

			transcript.insert([
				Transcript.Item(content: .said("", by: "Mira"), person: person, number: 1, pictures: [picture]),
				Transcript.Item(content: .said("Nice", by: "Noor"), person: Person(nick: "Noor", login: "noor", isMember: true), number: 2, answeredNumber: 1),
			])
			XCTAssertEqual(transcript.entries.last?.quote, .text(words, by: "Mira", isOwn: false))
			XCTAssertEqual(transcript.entries.first?.plainText, "Mira: \(words)")
		}
	}

	// MARK: - Choosing

	func testPaste() async throws {
		let (_, session) = try await startScript()

		try await wait { session.canSendPictures }

		let chat = session.publicChat
		let window = openWindow(NSHostingView(rootView: ChatView(model: try makeModel(bookmarks: []), session: session, chat: chat)), width: 900, height: 600)

		try await wait { self.find(PromptTextView.self, in: window.contentView).first?.pictureTarget != nil }

		let field = try XCTUnwrap(find(PromptTextView.self, in: window.contentView).first)
		let pasteboard = NSPasteboard.withUniqueName()

		defer { pasteboard.releaseGlobally() }

		func pictures(_ prepare: () throws -> Void) throws -> Int {
			pasteboard.clearContents()
			try prepare()

			XCTAssertEqual(pasteboard.hasPictures, !pasteboard.pictures.isEmpty)

			return pasteboard.pictures.count
		}

		let photo = try TestPicture.photo(.png), folder = try makeFolder("Files")
		let urls = [folder.appending(path: "a.png"), folder.appending(path: "b.txt"), folder.appending(path: "c.gif")]

		try urls.forEach { try photo.write(to: $0) }

		XCTAssertEqual(try pictures { pasteboard.setData(photo, forType: .png) }, 1)
		XCTAssertEqual(try pictures { pasteboard.setData(photo, forType: .png); pasteboard.setString("cells", forType: .string) }, 0)
		XCTAssertEqual(try pictures { pasteboard.setString("text", forType: .string) }, 0)
		XCTAssertEqual(try pictures { pasteboard.writeObjects(urls as [NSURL]) }, 2)
		XCTAssertEqual(try pictures { pasteboard.writeObjects([URL(string: "https://example.com/a.png")! as NSURL]) }, 0)

		// The animation comes before the still image of it.
		let animation = TestPicture.animation()

		XCTAssertEqual(try pictures {
			pasteboard.setData(photo, forType: .png)
			pasteboard.setData(animation, forType: NSPasteboard.PasteboardType(UTType.gif.identifier))
		}, 1)

		guard case .data(let data, _) = try XCTUnwrap(pasteboard.pictures.first) else { return XCTFail("no data") }

		XCTAssertEqual(data, animation)
		XCTAssertTrue(field.acceptableDragTypes.contains(.fileURL))
		field.pictureTarget?.add(pasteboard.pictures)
		try await wait { chat.pictures.items.count == 1 }
		XCTAssertTrue(field.string.isEmpty)
	}

	/// Without the right, there is nothing to see of it.
	func testRight() async throws {
		let (server, session) = try await startScript()

		try server.send("\(Self.privileges)|effective=read-history")
		try await wait { !session.canSendPictures }

		let window = openWindow(NSHostingView(rootView: ChatView(model: try makeModel(bookmarks: []), session: session, chat: session.publicChat)), width: 900, height: 600)

		try await wait { !self.find(PromptTextView.self, in: window.contentView).isEmpty }
		try await Task.sleep(for: .milliseconds(200))

		let field = try XCTUnwrap(find(PromptTextView.self, in: window.contentView).first)

		XCTAssertFalse(session.canSendPictures)
		XCTAssertNil(field.pictureTarget)
		XCTAssertFalse(field.acceptableDragTypes.contains(.fileURL))

		// An administrator gives it, which can be seen at once.
		try server.send("\(Self.privileges)|effective=read-history send-pictures")
		try await wait { session.canSendPictures && field.pictureTarget != nil }
	}

	// MARK: - Animations

	private final class SeenPictureView: AnimatedPictureView {
		var canBeSeen = true

		override var isVisible: Bool { canBeSeen }
	}

	func testAnimation() async throws {
		let file = try PictureFile(TestPicture.animation(delays: [2, 2, 2]))
		let view = SeenPictureView(PictureFrames(file, maximumSide: 60), count: file.frameCount)
		var endCount = 0, indexes: Set<Int> = []

		view.didEnd = { endCount += 1 }
		view.isPlaying = true
		try await wait {
			indexes.insert(view.index)

			return indexes.count == 3
		}
		XCTAssertNotNil(view.layer?.contents)

		// Behind another window, it stops where it is.
		view.canBeSeen = false
		try await Task.sleep(for: .milliseconds(100))

		let index = view.index

		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(view.index, index)
		view.canBeSeen = true
		try await wait { view.index != index }

		view.isPlaying = false
		try await Task.sleep(for: .milliseconds(50))
		XCTAssertEqual(endCount, 0)

		// Once, and then no more.
		view.repeats = false
		view.isPlaying = true
		try await wait { endCount == 1 }
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(view.index, 0)
		XCTAssertEqual(endCount, 1)

		// Without a window, nobody sees it.
		XCTAssertFalse(AnimatedPictureView(PictureFrames(file, maximumSide: 60), count: 3).isVisible)
	}

	/// Frames that take longer than they are shown.
	private final class SlowFrames: PictureFrames {
		private var isSlow: (Int) -> Bool = { _ in true }
		private var count = 0

		func slowDown(_ isSlow: @escaping @Sendable (Int) -> Bool) {
			self.isSlow = isSlow
		}

		override func frame(_ index: Int) -> Frame? {
			count += 1

			return super.frame(index).map { Frame(image: $0.image, duration: $0.duration, decodingTime: isSlow(count) ? $0.duration * 2 : .zero) }
		}
	}

	/// If the computer can't keep up, the still image is there again until somebody wants to see it move.
	func testSlowAnimation() async throws {
		let file = try PictureFile(TestPicture.animation(delays: [2, 2, 2])), frames = SlowFrames(file, maximumSide: 60)
		let view = SeenPictureView(frames, count: file.frameCount)
		var fallCount = 0

		view.didFallBehind = { [unowned view] in
			fallCount += 1
			view.isPlaying = false
		}
		view.isPlaying = true
		try await wait { fallCount == 1 }
		XCTAssertNil(view.layer?.contents)
		XCTAssertEqual(view.index, 0)

		// A slow one now and then is no reason.
		await frames.slowDown { $0 % 4 != 0 }
		view.isPlaying = true
		try await Task.sleep(for: .milliseconds(600))
		XCTAssertEqual(fallCount, 1)
		XCTAssertNotNil(view.layer?.contents)
		view.isPlaying = false
	}

	func testMotion() {
		XCTAssertEqual(PictureOptions().motion, .always)
		XCTAssertEqual([.always, .once, .onClick, .onHover].map { (motion: PictureOptions.Motion) in motion.with(reducedMotion: true) }, [.onClick, .onClick, .onClick, .onHover])
		XCTAssertEqual(PictureOptions.Motion.once.with(reducedMotion: false), .once)

		let motions = [PictureOptions.Motion.always, .once, .onHover, .onClick]

		XCTAssertEqual(motions.map(PicturePlayback().isPlaying), [true, true, false, false])
		XCTAssertEqual(motions.map(PicturePlayback().repeats), [true, false, true, true])
		XCTAssertEqual(motions.map(PicturePlayback(isHovered: true, hasEnded: true).isPlaying), [true, false, true, false])
		// A click decides for all of them.
		XCTAssertEqual(motions.map(PicturePlayback(isStarted: true, hasEnded: true).isPlaying), [true, true, true, true])
		XCTAssertEqual(motions.map(PicturePlayback(isStarted: false, isHovered: true).isPlaying), [false, false, false, false])
		XCTAssertTrue(PicturePlayback(isStarted: true).repeats(.once))

		// Without a button, the pointer starts it again.
		for motion in motions {
			var playback = PicturePlayback(isHovered: true)

			playback.stop(motion)
			XCTAssertFalse(playback.isPlaying(motion))
			playback.isHovered = true
			XCTAssertEqual(playback.isPlaying(motion), motion == .onHover)
		}
	}

	/// Many animations at once would need the whole computer.
	func testMovingCount() async throws {
		let file = try PictureFile(TestPicture.animation(delays: [2, 2, 2]))
		let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
		let views = (0..<AnimatedPictureView.maximumMovingCount + 4).map { _ in SeenPictureView(PictureFrames(file, maximumSide: 100), count: file.frameCount) }

		for view in views {
			view.frame = NSRect(x: 0, y: 0, width: 60, height: 40)
			container.addSubview(view)
			view.isPlaying = true
		}

		func movingCount() -> Int {
			views.count { $0.layer?.contents != nil }
		}

		try await wait { movingCount() == AnimatedPictureView.maximumMovingCount }
		try await Task.sleep(for: .milliseconds(500))
		XCTAssertEqual(movingCount(), AnimatedPictureView.maximumMovingCount)

		// Another one takes the place of one that has stopped.
		try XCTUnwrap(views.first { $0.layer?.contents != nil }).isPlaying = false
		try await wait { movingCount() == AnimatedPictureView.maximumMovingCount + 1 }
		views.forEach { $0.isPlaying = false }
	}

	// MARK: - Saving

	/// Pictures of a draft for something that is gone can be sent somewhere else.
	func testCopiedDraft() async throws {
		let (_, session) = try await startScript(), draft = session.publicChat.pictures
		let files = try [PictureFile(TestPicture.animation()), PictureFile(TestPicture.photo())]
		let pasteboard = NSPasteboard.withUniqueName()

		defer { pasteboard.releaseGlobally() }

		pasteboard.copy(files)
		XCTAssertTrue(pasteboard.hasPictures)
		draft.add(pasteboard.pictures, maximumCount: 4)
		try await wait { draft.readingCount == 0 }
		XCTAssertEqual(draft.originals.map(\.data), files.map(\.data))
	}

	func testExport() async throws {
		let animation = TestPicture.animation()
		let export = PictureExport(file: try PictureFile(animation), name: "../Harbor\n.app")
		let url = try makeFolder("Saved").appending(path: "Harbor.gif")
		let pasteboard = NSPasteboard.withUniqueName()

		defer { pasteboard.releaseGlobally() }

		try export.write(to: url)
		XCTAssertEqual(try Data(contentsOf: url), animation)
		// It comes from somebody else.
		XCTAssertNotNil(try url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)

		await export.copy(to: pasteboard)
		XCTAssertEqual(pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.gif.identifier)), animation)
		XCTAssertNotNil(pasteboard.data(forType: .png).flatMap { try? PictureFile($0) })

		// Something else is copied before that is ready.
		let copying = Task { await export.copy(to: pasteboard) }

		await Task.yield()
		pasteboard.clearContents()
		pasteboard.setString("Words", forType: .string)
		await copying.value
		XCTAssertEqual(pasteboard.string(forType: .string), "Words")
		XCTAssertNil(pasteboard.data(forType: .png))
	}
}
