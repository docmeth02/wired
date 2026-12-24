import Foundation
import Observation

/// The news of a server, the latest first.
@MainActor @Observable
final class News {
	struct Item: Identifiable {
		let id: Int
		let post: NewsPost
	}

	private(set) var items: [Item] = []
	private(set) var isLoading = false
	private(set) var unreadCount = 0

	/// What is typed but not posted.
	var draft = ""

	/// Whether the user sees the news.
	@ObservationIgnored var isShown = false {
		didSet {
			if isShown, unreadCount > 0 {
				unreadCount = 0
			}
		}
	}

	@ObservationIgnored private var incoming: [Item] = []
	@ObservationIgnored private var nextID = 0

	func startLoading() {
		incoming = []
		isLoading = true
	}

	/// Adds a post from the list, which has the latest first. The old list stays until the new one is complete.
	func receive(_ post: NewsPost) {
		guard isLoading else { return }

		incoming.append(makeItem(post))
	}

	func finishLoading() {
		guard isLoading else { return }

		items = incoming
		stopLoading()
	}

	func stopLoading() {
		incoming = []
		isLoading = false
	}

	/// Adds a new post.
	func add(_ post: NewsPost) {
		items.insert(makeItem(post), at: 0)

		if !isShown {
			unreadCount += 1
		}
	}

	private func makeItem(_ post: NewsPost) -> Item {
		defer { nextID += 1 }

		return Item(id: nextID, post: post)
	}
}
