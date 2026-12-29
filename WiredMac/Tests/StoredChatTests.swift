import SwiftUI
import XCTest

@testable import WiredMacKit

/// The stored public chat as several users see it at the same time, on a real server.
class StoredChatTests: ServerTestCase {
	override class var serverVersion: TestServer.Version { .extended }

	/// The lines that the server has numbered. All users should see the same ones.
	private func stored(_ session: Session) -> [String] {
		session.publicChat.transcript.entries.filter { $0.number != nil }.map(\.plainText)
	}

	private func line(_ text: String, in session: Session) throws -> Transcript.Entry {
		try XCTUnwrap(session.publicChat.transcript.entries.last { $0.plainText.contains(text) }, text)
	}

	private func wait(for lines: [String], in sessions: [Session], line: UInt = #line) async throws {
		do {
			try await wait(line: line) { sessions.allSatisfy { self.stored($0) == lines } }
		} catch {
			for session in sessions {
				XCTAssertEqual(stored(session), lines, line: line)
			}

			throw error
		}
	}

	private func say(_ text: String, as session: Session, to sessions: [Session]) async throws {
		session.submit(FormattedText(text), in: session.publicChat)
		try await wait { sessions.allSatisfy { self.stored($0).last?.hasSuffix(": \(text)") == true } }
	}

	private func edit(_ text: String, to newText: String, as session: Session) async throws {
		session.publicChat.edit(try line(text, in: session))
		session.submit(FormattedText(newText), in: session.publicChat)
		try await wait { session.publicChat.editing == nil }
	}

	/// Puts the chat into a window, as only a view knows what the user can read.
	private func show(_ session: Session) {
		_ = openWindow(NSHostingView(rootView: Transcription(chat: session.publicChat)), width: 500, height: 1000)
	}

	/// The administrator, a member and a guest.
	private func logInAll(to server: TestServer) async throws -> (alex: Session, mira: Session, noor: Session) {
		try await server.order("account mira react=1")

		let alex = try await logIn("Alex", to: server, login: "admin")
		let mira = try await logIn("Mira", to: server, login: "mira")
		let noor = try await logIn("Noor", to: server)

		for session in [alex, mira, noor] {
			session.settings.reconnectsAutomatically = true
			try await wait { session.rights != nil && session.publicChat.people.count == 3 }
		}

		return (alex, mira, noor)
	}

	func testEditingAndDeleting() async throws {
		let server = try await startServer(.wired)
		let (alex, mira, noor) = try await logInAll(to: server)
		let all = [alex, mira, noor]

		try await say("one", as: alex, to: all)
		try await say("two", as: mira, to: all)
		try await say("three", as: noor, to: all)
		noor.submit("/me waves", in: noor.publicChat)
		try await wait(for: ["Alex: one", "Mira: two", "Noor: three", "Noor waves"], in: all)
		XCTAssertEqual(alex.publicChat.unreadCount, 3)
		XCTAssertEqual(noor.publicChat.unreadCount, 2)

		for (session, text, canEdit, canDelete) in [(alex, "one", true, true), (alex, "three", false, true), (mira, "two", true, true), (mira, "one", false, false),
			(noor, "three", true, true), (noor, "waves", true, true), (noor, "two", false, false)] {
			XCTAssertEqual(session.canEdit(try line(text, in: session), in: session.publicChat), canEdit, text)
			XCTAssertEqual(session.canDelete(try line(text, in: session), in: session.publicChat), canDelete, text)
		}

		try await edit("one", to: "first", as: alex)
		try await edit("three", to: "third,\nand last", as: noor)
		mira.delete(try line("two", in: mira))
		alex.delete(try line("waves", in: alex))

		let last = "Noor: third,\(noor.takesLinesInChat ? "\n" : " ")and last (edited)"

		try await wait(for: ["Alex: first (edited)", last], in: all)

		// The topic is an entry as well. Without its entry, the chat has none.
		alex.setTopic("Friday", of: alex.publicChat)
		try await wait { all.allSatisfy { $0.publicChat.topic?.text == "Friday" } }
		XCTAssertFalse(mira.canDelete(try line("Friday", in: mira), in: mira.publicChat))
		alex.delete(try line("Friday", in: alex))
		try await wait { all.allSatisfy { $0.publicChat.topic?.text == "" } }

		let lines = ["Alex: first (edited)", last, "Alex has removed the topic"]

		try await wait(for: lines, in: all)
		XCTAssertEqual(alex.publicChat.unreadCount, 1)

		// Those who come later see the same, and another guest is somebody else.
		let zoe = try await logIn("Zoe", to: server)

		try await wait(for: lines, in: [zoe])
		XCTAssertFalse(zoe.canEdit(try line("third", in: zoe), in: zoe.publicChat))
		XCTAssertNil(alerts.current)

		// The server wants fewer changes than that.
		do {
			for _ in 0..<30 {
				try? await mira.perform([.deleteEntry(1000)])
			}

			try await mira.perform([.deleteEntry(1000)])
			XCTFail("no error")
		} catch let error as ServerError {
			XCTAssertEqual(error.code, .tooManyRequests)
			XCTAssertTrue((1...60).contains(error.retryDelay ?? 0))
		}
	}

	/// The server ends in an orderly way or not, and all come back by themselves.
	func testRestart() async throws {
		let server = try await startServer(.wired)
		let (alex, mira, noor) = try await logInAll(to: server)
		let all = [alex, mira, noor]
		var lines: [String] = []

		alex.setTopic("Friday", of: alex.publicChat)
		lines.append("Alex has set the topic “Friday”")
		try await wait(for: lines, in: all)

		for order in ["restart", "kill"] {
			let counts = all.map(\.connectionCount)

			try await say("before \(order)", as: noor, to: all)
			try await say("mine, \(order)", as: mira, to: all)
			lines += ["Noor: before \(order)", "Mira: mine, \(order)"]
			try await wait(for: lines, in: all)
			try await server.order(order)
			try await wait { zip(all, counts).allSatisfy { $0.connectionCount > $1 && $0.isConnected && $0.publicChat.people.count == 3 } }
			try await say("after \(order)", as: alex, to: all)
			lines.append("Alex: after \(order)")
			try await wait(for: lines, in: all)
			XCTAssertEqual(all.map(\.publicChat.topic?.text), ["Friday", "Friday", "Friday"])

			// A guest is somebody else now, and a member isn't.
			XCTAssertFalse(noor.canEdit(try line("before \(order)", in: noor), in: noor.publicChat))
			try await edit("mine, \(order)", to: "still mine, \(order)", as: mira)
			lines[lines.count - 2] = "Mira: still mine, \(order) (edited)"
			try await wait(for: lines, in: all)
		}

		XCTAssertNil(alerts.current)
	}

	/// What happens while a user is away. The others see the same as this one afterwards.
	func testAbsence() async throws {
		let server = try await startServer(.wired)
		let (alex, mira, noor) = try await logInAll(to: server)

		for text in ["one", "two", "three"] {
			try await say(text, as: noor, to: [alex, mira, noor])
		}

		mira.shownPage = .chat
		alex.kick(try XCTUnwrap(alex.publicChat.people.first { $0.nick == "Mira" }), reason: "")
		try await wait { !mira.isConnected && alex.publicChat.people.count == 2 }
		mira.shownPage = nil
		try await edit("one", to: "first", as: noor)
		alex.delete(try line("two", in: alex))
		try await say("four", as: noor, to: [alex, noor])
		mira.reconnect()
		try await wait(for: ["Noor: first (edited)", "Noor: three", "Noor: four"], in: [alex, mira, noor])
		// She has read the others before.
		try await wait { mira.publicChat.unreadCount == 1 }
		XCTAssertEqual(mira.publicChat.firstUnreadID, try line("four", in: mira).id)

		// She reads it with another client. Guests have nothing in common.
		let other = try await logIn("Mira 2", to: server, login: "mira")

		try await wait { other.publicChat.unreadCount == 1 }
		show(other)
		other.shownPage = .chat
		try await wait { mira.publicChat.unreadCount == 0 && mira.publicChat.firstUnreadID == nil }
		XCTAssertEqual(alex.publicChat.unreadCount, 3)
		XCTAssertNil(alerts.current)
	}

	/// A client for Wired 1.1 takes part, but doesn't learn about changes, and what it says is stored as well.
	func testOldClient() async throws {
		let server = try await startServer(.wired)
		let (alex, mira, noor) = try await logInAll(to: server)
		let all = [alex, mira, noor]

		try await say("before", as: mira, to: all)
		try await server.order("wire")
		try await wait { all.allSatisfy { $0.publicChat.people.count == 4 } }

		let nick = try XCTUnwrap(alex.publicChat.people.first { !["Alex", "Mira", "Noor"].contains($0.nick) }?.nick)

		try await say("a mistake", as: mira, to: all)
		try await server.order("shows a mistake")
		try await server.order("type hello from wire")
		try await server.order("type /me waves")
		try await wait(for: ["Mira: before", "Mira: a mistake", "\(nick): hello from wire", "\(nick) waves"], in: all)
		try await edit("a mistake", to: "corrected", as: mira)
		alex.delete(try line("hello from wire", in: alex))
		alex.setTopic("Friday", of: alex.publicChat)
		try await server.order("shows Friday")
		try await wait(for: ["Mira: before", "Mira: corrected (edited)", "\(nick) waves", "Alex has set the topic “Friday”"], in: all)
		alex.delete(try line("Friday", in: alex))
		try await wait { all.allSatisfy { $0.publicChat.topic?.text == "" } }
		try await say("after", as: noor, to: all)
		try await server.order("shows after")

		for text in ["before", "corrected", "Unknown"] {
			try await server.order("hides \(text)")
		}

		XCTAssertNil(alerts.current)
	}

	/// The formatting is stored with the text, and changes with it. A client for Wired 1.1 gets marks and addresses.
	func testFormatting() async throws {
		let server = try await startServer(.wired)
		let (alex, mira, noor) = try await logInAll(to: server)
		let all = [alex, mira, noor]

		func last(_ session: Session) -> FormattedText? {
			session.publicChat.transcript.entries.last { $0.number != nil }?.content.text
		}

		func say(_ text: FormattedText, line: UInt = #line) async throws {
			mira.submit(text, in: mira.publicChat)
			try await wait(line: line) { all.allSatisfy { last($0) == text } && mira.publicChat.editing == nil }
		}

		try await server.order("wire")
		try await wait { all.allSatisfy { $0.takesFormatting && $0.publicChat.people.count == 4 } }

		// One of each kind, with letters of several bytes before them.
		for (text, style, fallback) in [
			("Grüße an 👨‍👩‍👧 alle", "bold:0,7 strike:2,2 italic:11,18 color:30,4:bright-red", "Grüße an"),
			("see the manual", "quote:0,14 link:8,6:https://example.org/m?a=1#b", "> see the manual (https://example.org/m?a=1#b)"),
			("run make", "item:0,8:4 code:4,4", "- run make"),
			("two  words", "pre:0,10", "two"),
		] {
			try await say(FormattedText(received: text, style: style))
			XCTAssertEqual(last(noor)?.attribute, style)
			try await server.order("shows <Mira> \(fallback)")
		}

		// What is typed is no formatting.
		try await say("*stars* _and_ `more`")
		try await server.order("shows *stars* _and_ `more`")
		XCTAssertEqual(last(alex)?.styles, [])

		// A new text has only its own formatting, or none.
		try await say(FormattedText(received: "first text", style: "bold:0,5"))
		mira.publicChat.edit(try line("first text", in: mira))
		try await say(FormattedText(received: "second text", style: "italic:0,6"))
		mira.publicChat.edit(try line("second text", in: mira))
		try await say("third text")
		XCTAssertEqual(last(alex)?.styles, [])

		let topic = FormattedText(received: "Friday in the harbor", style: "color:0,6:green link:14,6:http://harbor.example/")

		alex.setTopic(topic, of: alex.publicChat)
		try await wait { all.allSatisfy { $0.publicChat.topic?.text == topic } }
		try await server.order("shows Friday in the harbor (http://harbor.example/)")

		// It is the same from the stored data.
		let texts = alex.publicChat.transcript.entries.filter { $0.number != nil }.map(\.content.text)

		try await server.order("restart")
		try await wait { all.allSatisfy { $0.connectionCount == 2 && $0.isConnected && $0.publicChat.topic?.text == topic } }

		let zoe = try await logIn("Zoe", to: server)

		for session in all + [zoe] {
			try await wait { session.publicChat.transcript.entries.filter { $0.number != nil }.map(\.content.text) == texts }
		}

		XCTAssertNil(alerts.current)
	}

	/// What is too old goes without a message, and is missing at the next login.
	func testExpiry() async throws {
		let server = try await startServer(.wired)
		let (alex, mira, noor) = try await logInAll(to: server)

		try await say("old", as: noor, to: [alex, mira, noor])
		alex.setTopic("Friday", of: alex.publicChat)
		try await wait { mira.publicChat.topic?.text == "Friday" }
		try await Task.sleep(for: .seconds(4))
		try await say("new", as: noor, to: [alex, mira, noor])
		try await server.order("history 3")
		try await wait { mira.agreement?.parameters.historyDuration == 3 }
		try await server.order("history 3600")
		try await wait { mira.agreement?.parameters.historyDuration == 3600 }
		XCTAssertEqual(stored(mira), ["Noor: old", "Alex has set the topic “Friday”", "Noor: new"])

		// Whoever tries to delete a line that is gone doesn't keep it.
		alex.delete(try line("old", in: alex))
		try await wait { self.alerts.current != nil }
		XCTAssertEqual(alerts.failure?.title.contains("Not Found"), true)
		alerts.dismiss()
		try await wait(for: ["Alex has set the topic “Friday”", "Noor: new"], in: [alex])

		try await server.order("restart")
		try await wait(for: ["Alex has set the topic “Friday”", "Noor: new"], in: [alex, mira])
	}

	/// Rights that are given and taken away while the users are there.
	func testRights() async throws {
		let server = try await startServer(.wired)
		let (alex, mira, noor) = try await logInAll(to: server)

		for number in 1...30 {
			alex.submit(FormattedText("Line \(number)."), in: alex.publicChat)
		}

		try await wait { self.stored(mira).count == 30 }

		let zoe = try await logIn("Zoe", to: server)

		show(zoe)
		try await wait { self.stored(zoe).count == 25 }
		XCTAssertEqual(zoe.historyAccess, .latest)
		try await server.order("account guest read-history=1")
		try await wait { zoe.historyAccess == .all && self.stored(zoe).count == 30 }
		XCTAssertEqual(stored(zoe), stored(alex))

		let target = try line("Line 7.", in: mira)

		XCTAssertFalse(mira.canDelete(target, in: mira.publicChat))
		try await server.order("account mira moderate=1")
		try await wait { mira.canDelete(target, in: mira.publicChat) }
		XCTAssertFalse(mira.privileges.clearNews)
		mira.delete(target)
		try await wait { [alex, mira, noor, zoe].allSatisfy { self.stored($0).count == 29 } }

		// Until the right is gone.
		try await server.order("account mira moderate=0")
		try await wait { !mira.canDelete(try! self.line("Line 8.", in: mira), in: mira.publicChat) }
		XCTAssertNil(alerts.current)
		mira.delete(try line("Line 8.", in: mira))
		try await wait { self.alerts.current != nil }
		XCTAssertEqual(alerts.failure?.title.contains("Permission Denied"), true)
		XCTAssertEqual(stored(alex).count, 29)
		alerts.dismiss()

		// Without any of the rights, the chat begins with the login.
		try await server.order("account guest read-history=0 read-latest=0")

		let olga = try await logIn("Olga", to: server)

		show(olga)
		try await say("Hello Olga", as: alex, to: [olga])
		XCTAssertEqual(olga.historyAccess, .none)
		XCTAssertEqual(stored(olga), ["Alex: Hello Olga"])
		try await server.order("account guest read-history=0 read-latest=1")
		try await wait { olga.historyAccess == .latest && self.stored(olga).count > 1 }
		XCTAssertEqual(stored(olga), stored(alex).suffix(stored(olga).count))
		XCTAssertTrue([25, 26].contains(stored(olga).count), "\(stored(olga).count)")
	}

	/// The administrator switches the history off and on again.
	func testWithoutHistory() async throws {
		let server = try await startServer(.wired)
		let (alex, mira, noor) = try await logInAll(to: server)
		let all = [alex, mira, noor]

		try await say("one", as: mira, to: all)
		try await server.order("history 0")
		try await wait { all.allSatisfy { $0.agreement?.parameters.historyDuration == 0 } }
		XCTAssertFalse(mira.canEdit(try line("one", in: mira), in: mira.publicChat))
		XCTAssertFalse(alex.canDelete(try line("one", in: alex), in: alex.publicChat))
		mira.submit("two", in: mira.publicChat)
		try await wait { all.allSatisfy { $0.publicChat.transcript.entries.last?.plainText == "Mira: two" } }

		let zoe = try await logIn("Zoe", to: server)

		try await wait { zoe.rights != nil }
		mira.submit("three", in: mira.publicChat)
		try await wait { zoe.publicChat.transcript.entries.last?.plainText == "Mira: three" }
		XCTAssertFalse(zoe.publicChat.transcript.entries.contains { $0.plainText.contains("The server stores this chat") || $0.plainText == "Mira: two" })

		try await server.order("history 3600")
		try await wait { zoe.publicChat.transcript.entries.contains { $0.plainText == "The server stores this chat for up to 1 hour" } }
		mira.submit("four", in: mira.publicChat)
		try await wait { (all + [zoe]).allSatisfy { self.stored($0).last == "Mira: four" } }
		XCTAssertTrue(mira.canEdit(try line("four", in: mira), in: mira.publicChat))
		XCTAssertNil(alerts.current)
	}

	/// The administrator removes the database, so that the numbers begin again.
	func testOtherData() async throws {
		let server = try await startServer(.wired)
		let (alex, mira, noor) = try await logInAll(to: server)
		let all = [alex, mira, noor]

		for text in ["one", "two", "three"] {
			try await say(text, as: noor, to: all)
		}

		mira.shownPage = .chat
		try await server.order("reset")
		try await wait { all.allSatisfy { $0.connectionCount == 2 && $0.isConnected && $0.publicChat.people.count == 3 } }
		try await say("new", as: noor, to: all)
		try await wait(for: ["Noor: new"], in: all)
		XCTAssertEqual(alex.publicChat.unreadCount, 1)
		XCTAssertEqual(mira.publicChat.unreadCount, 0)
		XCTAssertNil(alerts.current)
	}
}

/// The same with the script that other tests use, so that it behaves like the server.
final class SimulatedStoredChatTests: StoredChatTests {
	override class var serverVersion: TestServer.Version { .simulated }
}
