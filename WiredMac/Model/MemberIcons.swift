import Foundation

/// The last known pictures of the members of a server, for what they have written while they are not online. Guests have none,
/// as anybody can take their names.
@MainActor
final class MemberIcons {
	private struct Known {
		var icon: Icon
		/// The higher, the later the member was seen.
		var order: Int
	}

	private static let maximumCount = MemberIconCache.usualCount

	/// Called when the pictures from the disk are there.
	var didLoad: () -> Void = {}

	private let server: ServerAddress
	private let cache: MemberIconCache?
	private var store: String?
	private var known: [String: Known] = [:]
	private var lastOrder = 0
	/// Who has no picture any more, whatever is still on the disk, as long as that is being read.
	private var removed: Set<String>?
	/// What is being done on the disk, one after the other.
	private var work: Task<Void, Never>?

	init(server: ServerAddress, cache: MemberIconCache?) {
		self.server = server
		self.cache = cache
	}

	/// The login of a member always means the same one only as long as the server has the same data.
	func connectionBegan(store: String?) {
		guard store != self.store else { return }

		self.store = store
		(known, removed) = ([:], nil)

		guard let cache, let section else { return }

		let previous = work

		removed = []
		work = Task { [weak self] in
			await previous?.value

			let members = await cache.members(of: section)

			if let self, store == self.store {
				add(members)
			}
		}
	}

	private var section: CacheSection? {
		store.flatMap { $0.isEmpty ? nil : CacheSection(server: server, store: $0) }
	}

	/// What has happened meanwhile is newer.
	private func add(_ members: [MemberIconCache.Member]) {
		for (index, member) in members.enumerated() where known[member.login] == nil && removed?.contains(member.login) != true {
			known[member.login] = Known(icon: member.icon, order: -index)
		}

		removed = nil
		trim()
		didLoad()
	}

	subscript(login: String) -> Icon? {
		known[login]?.icon
	}

	/// Takes what these members have now, or `nil` for those without a picture.
	func update(_ icons: [String: Icon?]) {
		guard !icons.isEmpty else { return }

		for (login, icon) in icons {
			lastOrder += 1
			known[login] = icon.map { Known(icon: $0, order: lastOrder) }

			if icon == nil {
				removed?.insert(login)
			} else {
				removed?.remove(login)
			}
		}

		trim()

		guard let cache, let section else { return }

		work = Task { [previous = work] in
			await previous?.value
			await cache.save(icons, of: section)
		}
	}

	/// Gives up those who were seen first if there are too many.
	private func trim() {
		guard known.count > Self.maximumCount else { return }

		let obsolete = known.sorted { $0.value.order < $1.value.order }.prefix(known.count - Self.maximumCount)

		obsolete.forEach { known[$0.key] = nil }
	}
}
