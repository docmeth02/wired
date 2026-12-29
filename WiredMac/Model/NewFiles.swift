import Foundation
import Observation

/// What is new among the files of a server.
@MainActor @Observable
final class NewFiles {
	enum Period: CaseIterable {
		/// Since the last visit.
		case visit
		case month
	}

	/// Files of the same folder, which are too many to list each of them.
	struct Group: Equatable {
		var path: String
		var files: [NewFile]
	}

	struct Row: Identifiable, Equatable {
		enum Content: Equatable {
			case file(NewFile)
			case group(Group)
		}

		var content: Content
		/// The group that contains it.
		var group: String?

		var id: String {
			switch content {
			case .file(let file): file.file.path
			case .group(let group): group.path
			}
		}
	}

	private static let pageLength = 1000
	private static let maximumCount = 5000
	private static let month: TimeInterval = 30 * 24 * 3600
	/// So many files of a folder are shown as a group.
	private static let minimumGroup = 5

	/// The latest first.
	private var files: [NewFile] = []
	/// Since when they are known, or `nil` before they are loaded.
	private var start: Date?
	/// When the last visit began. This is `nil` at the first one, when nothing is new.
	private(set) var lastVisit: Date?
	private(set) var isLoading = false
	/// The files that are new since the last visit, for the marks in lists.
	private(set) var newPaths: Set<String> = []
	private(set) var rows: [Row] = []
	private(set) var expanded: Set<String> = []
	var selection: Set<Row.ID> = []

	var period = Period.visit {
		didSet {
			if period != oldValue {
				selection = []
				update()
				load()
			}
		}
	}

	/// The highest number that the page has shown.
	private var seen: UInt64 = 0
	/// The data of the server, which the numbers belong to.
	@ObservationIgnored private var store: String?
	/// Whether it is decided since when files are new.
	@ObservationIgnored private var hasBegun = false

	@ObservationIgnored private weak var session: Session?
	@ObservationIgnored private var loading: Task<Void, Never>?

	init(session: Session) {
		self.session = session
	}

	var canList: Bool {
		session.map { $0.isConnected && $0.hasNewFiles } == true
	}

	/// The files since the last visit that the page has not shown yet.
	var unseenCount: Int {
		newFiles(since: lastVisit).count { $0.number > seen }
	}

	/// All files since the last visit.
	var newCount: Int {
		newFiles(since: lastVisit).count
	}

	var shownFiles: [NewFile] {
		newFiles(since: periodStart)
	}

	private var periodStart: Date? {
		period == .visit ? lastVisit : monthStart
	}

	private var monthStart: Date {
		.now + (session?.serverTimeOffset ?? 0) - Self.month
	}

	/// Whether all files of the period are known, also if there are none.
	var isLoaded: Bool {
		start.map { $0 <= periodStart ?? .distantPast } == true
	}

	private func newFiles(since date: Date?) -> [NewFile] {
		date.map { date in files.filter { $0.found >= date } } ?? []
	}

	// MARK: - Connection

	/// The first connection decides since when files are new. A connection that was only interrupted is the same visit.
	func connectionBegan(lastVisit: Date?) {
		guard let session else { return }

		// The server can be another one than before.
		guard canList else {
			(files, start, seen) = ([], nil, 0)

			return update()
		}

		updateStore()

		if !hasBegun {
			let key = "\(session.login)@\(session.address.key)"

			hasBegun = true
			self.lastVisit = lastVisit ?? session.settings.lastVisits[key]
			period = self.lastVisit == nil ? .month : .visit

			if lastVisit == nil {
				session.settings.lastVisits[key] = .now + session.serverTimeOffset
			}
		}

		load()
	}

	/// The server has other data while the connection goes on.
	func storeChanged() {
		updateStore()
		load()
	}

	private func updateStore() {
		let newStore = session?.agreement?.parameters.store

		guard newStore != store else { return }

		(store, files, start, seen) = (newStore, [], nil, 0)
		update()
	}

	func connectionEnded() {
		loading?.cancel()
		isLoading = false
	}

	/// Loads the list. Another call begins anew.
	func load() {
		guard canList else { return }

		let start = min(lastVisit ?? monthStart, period == .visit ? .distantFuture : monthStart)

		isLoading = true
		loading?.cancel()
		loading = Task {
			do {
				let files = try await list(since: start)

				guard !Task.isCancelled else { return }

				(self.files, self.start) = (files, start)
				update()
			} catch {
				guard !Task.isCancelled else { return }

				if let error = error as? ServerError {
					session?.show(error)
				}
			}

			isLoading = false
		}
	}

	private func list(since start: Date) async throws -> [NewFile] {
		var files: [NewFile] = []
		var hasMore = true

		while hasMore, files.count < Self.maximumCount {
			let last = files.last?.number

			hasMore = false
			try await session?.perform([.newFiles(since: start, before: last, limit: Self.pageLength)]) { message in
				switch message {
				case .newFile(let file) where file.number < files.last?.number ?? .max && files.count < Self.maximumCount: files.append(file)
				case .commandEnded(_, _, hasMore: true, _, _, _, _): hasMore = true
				default: break
				}
			}

			// A server that repeats itself would never end.
			hasMore = hasMore && files.last?.number != last
		}

		return files
	}

	/// The page is shown with all that is there.
	func see() {
		if canList, start != nil {
			seen = max(seen, files.first?.number ?? 0)
		}
	}

	// MARK: - Rows

	func toggle(_ group: String) {
		expanded.formSymmetricDifference([group])
		update()
	}

	func setExpanded(_ isExpanded: Bool, _ group: String) {
		if expanded.contains(group) != isExpanded {
			toggle(group)
		}
	}

	private func update() {
		newPaths = Set(newFiles(since: lastVisit).map(\.file.path))
		rows = Self.groups(of: shownFiles).flatMap { row in
			guard case .group(let group) = row.content, expanded.contains(group.path) else { return [row] }

			return [row] + group.files.map { Row(content: .file($0), group: group.path) }
		}
		selection.formIntersection(rows.map(\.id))
	}

	/// Many files of the same folder are a group, which is where its latest file would be.
	static func groups(of files: [NewFile]) -> [Row] {
		let folders = Dictionary(grouping: files) { RemotePath.parent(of: $0.file.path) }.filter { $0.value.count >= minimumGroup }
		var finished: Set<String> = []

		return files.compactMap { file in
			let path = RemotePath.parent(of: file.file.path)

			guard let grouped = folders[path] else { return Row(content: .file(file)) }

			return finished.insert(path).inserted ? Row(content: .group(Group(path: path, files: grouped))) : nil
		}
	}

	/// What the selected rows stand for. What is in a selected group is not there twice.
	func files(of selection: Set<Row.ID>) -> [RemoteFile] {
		rows.filter { selection.contains($0.id) && $0.group.map(selection.contains) != true }.flatMap { row in
			switch row.content {
			case .file(let file): [file.file]
			case .group(let group): group.files.map(\.file)
			}
		}
	}
}
