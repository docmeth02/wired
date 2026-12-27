import SwiftUI
import XCTest

@testable import WiredMacKit

/// The text of a chat as it changes.
struct Transcription: View {
	let chat: Chat

	var body: some View {
		TranscriptView(transcript: chat.transcript, look: ChatLook(), firstUnreadID: chat.firstUnreadID, controller: chat.transcriptController)
	}
}

/// The views in windows that are not shown.
class ViewTestCase: ServerTestCase {
	func makeModel(bookmarks: [String], browser: FakeBrowser = FakeBrowser()) throws -> AppModel {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))

		settings.profile = Profile(nick: "Alex", status: "Keeping the lights on")
		settings.bookmarks = bookmarks.map { name in
			Bookmark(name: name, address: ServerAddress(host: "\(name.lowercased()).example.com"), login: "guest")
		}

		let model = AppModel(settings: settings, certificates: certificates, passwords: TestPasswords(), serviceBrowser: browser)

		// Whatever the language of the system is, the images are the same.
		model.language = AppLanguage(applicationID: nil) { Bundle.main.preferredLocalizations }

		return model
	}

	/// Connects the administrator to a server with these files, whose sizes are only claimed. Folders end with a slash.
	func connect(_ model: AppModel, files: [(path: String, size: Int64)]) async throws -> (session: Session, server: TestServer, remote: URL) {
		let server = try await startServer(.proxied)
		let path = await server.nextLine()
		let remote = URL(filePath: try XCTUnwrap(path), directoryHint: .isDirectory)

		for name in ["readme.txt", "folder"] {
			try FileManager.default.removeItem(at: remote.appending(path: name))
		}

		for (path, size) in files {
			let url = remote.appending(path: path)

			if path.hasSuffix("/") {
				try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
			} else {
				XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
				truncate(url.path, size)
			}
		}

		model.settings.downloadFolder = try makeFolder("Downloads")
		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.last?.address == server.address && model.sessions.last?.privileges.deleteFiles == true }

		return (try XCTUnwrap(model.sessions.last), server, remote)
	}
}
