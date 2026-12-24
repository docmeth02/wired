import Foundation
import Observation

/// The news of a server, the latest first.
@MainActor @Observable
final class News {
	struct Item: Identifiable {
		let id: Int
		let post: NewsPost
	}

	/// Older posts are not shown.
	private static let maximumPosts = 5000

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
	/// Posts that have come during loading, which may be missing in the list.
	@ObservationIgnored private var added: [Item] = []
	@ObservationIgnored private var nextID = 0

	func startLoading() {
		incoming = []
		added = []
		isLoading = true
	}

	/// Adds a post from the list, which has the latest first. The old list stays until the new one is complete.
	func receive(_ post: NewsPost) {
		guard isLoading, incoming.count < Self.maximumPosts else { return }

		incoming.append(makeItem(post))
	}

	func finishLoading() {
		guard isLoading else { return }

		let latest = incoming.prefix(added.count).map(\.post)

		items = Array((added.filter { !latest.contains($0.post) } + incoming).prefix(Self.maximumPosts))
		stopLoading()
	}

	func stopLoading() {
		incoming = []
		added = []
		isLoading = false
	}

	/// Adds a new post.
	func add(_ post: NewsPost) {
		let item = makeItem(post)

		items.insert(item, at: 0)

		if items.count > Self.maximumPosts {
			items.removeLast()
		}

		if isLoading, added.count < Self.maximumPosts {
			added.insert(item, at: 0)
		}

		if !isShown {
			unreadCount += 1
		}
	}

	private func makeItem(_ post: NewsPost) -> Item {
		defer { nextID += 1 }

		return Item(id: nextID, post: post)
	}
}
