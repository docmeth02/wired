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
	private static let maximumBytes = 20_000_000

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
	@ObservationIgnored private var incomingBytes = 0
	/// Posts that have come during loading, which may be missing in the list.
	@ObservationIgnored private var added: [Item] = []
	@ObservationIgnored private var nextID = 0

	func startLoading() {
		stopLoading()
		isLoading = true
	}

	/// Adds a post from the list, which has the latest first. The old list stays until the new one is complete.
	func receive(_ post: NewsPost) {
		guard isLoading, incoming.count < Self.maximumPosts, incomingBytes < Self.maximumBytes else { return }

		incomingBytes += post.byteCount
		incoming.append(makeItem(post))
	}

	func finishLoading() {
		guard isLoading else { return }

		let latest = incoming.prefix(added.count).map(\.post)

		items = Self.latest(of: added.filter { !latest.contains($0.post) } + incoming)
		stopLoading()
	}

	func stopLoading() {
		incoming = []
		incomingBytes = 0
		added = []
		isLoading = false
	}

	/// Adds a new post.
	func add(_ post: NewsPost) {
		let item = makeItem(post)

		items = Self.latest(of: [item] + items)

		if isLoading {
			added = Self.latest(of: [item] + added)
		}

		if !isShown {
			unreadCount += 1
		}
	}

	/// Those that are not too many or too long, but at least one.
	private static func latest(of items: [Item]) -> [Item] {
		var bytes = 0

		return Array(items.prefix(maximumPosts).prefix { item in
			defer { bytes += item.post.byteCount }

			return bytes < maximumBytes
		})
	}

	private func makeItem(_ post: NewsPost) -> Item {
		defer { nextID += 1 }

		return Item(id: nextID, post: post)
	}
}

private extension NewsPost {
	var byteCount: Int {
		nick.utf8.count + text.utf8.count
	}
}
