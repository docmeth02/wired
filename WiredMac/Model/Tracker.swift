import Foundation
import Observation

/// A server in the list of a tracker.
struct ListedServer: Identifiable, Sendable {
	let id: Int
	let server: TrackedServer
	/// `nil` if the tracker gave none that can be used.
	let address: ServerAddress?
	/// The name, or the address if there is none.
	let name: String

	// Tables sort by these. What is not known counts as less than nothing.
	var userCount: Int64 { server.userCount.map(Int64.init) ?? -1 }
	var speed: Int64 { server.speed.map(Int64.init) ?? -1 }
	var fileCount: Double { server.fileCount.map(Double.init) ?? -1 }
	var fileSize: Double { server.fileSize.map(Double.init) ?? -1 }
	var guests: Int { server.allowsGuests ? 1 : 0 }
	var downloads: Int { server.allowsDownloads ? 1 : 0 }

	init(id: Int, server: TrackedServer) {
		self.id = id
		self.server = server
		address = ServerAddress(server.url)
		name = server.name.isEmpty ? address?.displayName ?? server.url : server.name
	}
}

/// The servers of a tracker, and what the user wants to see of them.
@MainActor @Observable
final class Tracker {
	let address: ServerAddress

	private(set) var categories: [String] = []
	private(set) var isIncomplete = false
	private(set) var isLoading = false
	/// Whether the servers have been loaded.
	private(set) var isLoaded = false
	/// The servers that fit the filter, in order.
	private(set) var servers: [ListedServer] = []
	private var allServers: [ListedServer] = []

	/// Whether there are servers without the filter.
	var hasServers: Bool { !allServers.isEmpty }

	var searchText = "" {
		didSet { update() }
	}

	/// Shows only the servers in it, and in the categories below.
	var category: String? {
		didSet { update() }
	}

	var order = [KeyPathComparator(\ListedServer.name, comparator: .localizedStandard)] {
		didSet { update() }
	}

	var selection: ListedServer.ID?

	private let certificates: CertificateStore
	private let alerts: AlertQueue
	@ObservationIgnored private var loading: Task<Void, Never>?
	@ObservationIgnored private var questionID: AlertQueue.CertificateQuestion.ID?
	@ObservationIgnored private var isCancelled = false

	init(address: ServerAddress, certificates: CertificateStore, alerts: AlertQueue) {
		self.address = address
		self.certificates = certificates
		self.alerts = alerts
	}

	var selectedServer: ListedServer? {
		servers.first { $0.id == selection }
	}

	func loadIfNeeded() {
		if !isLoaded, !isLoading {
			load()
		}
	}

	func load() {
		load(accepting: nil)
	}

	/// The user has removed the tracker or changed its address.
	func cancel() {
		isCancelled = true
		loading?.cancel()
		isLoading = false

		if let questionID {
			alerts.withdraw(questionID)
		}
	}

	private func load(accepting change: CertificateChange?) {
		guard !isCancelled else { return }

		loading?.cancel()
		isLoading = true
		loading = Task {
			do {
				if let change {
					try Task.checkCancellation()
					try await certificates.accept(change)
				}

				let listing = try await TrackerListing(from: address, certificates: certificates)

				guard !Task.isCancelled else { return }

				finish(listing)
			} catch {
				guard !Task.isCancelled else { return }

				if case LinkError.certificateChanged(let change) = error {
					let question = AlertQueue.CertificateQuestion(change: change, isTracker: true) { [self] in
						load(accepting: change)
					}

					questionID = question.id
					alerts.show(.certificate(question))
				} else {
					alerts.show(error, of: address.displayName(of: .tracker))
				}
			}

			isLoading = false
		}
	}

	private func finish(_ listing: TrackerListing) {
		isLoaded = true
		isIncomplete = listing.isIncomplete
		selection = nil
		allServers = listing.servers.enumerated().map { ListedServer(id: $0, server: $1) }
		categories = Set(listing.categories).sorted(using: .localizedStandard)

		if let category, !categories.contains(category) {
			self.category = nil
		} else {
			update()
		}
	}

	private func update() {
		let text = searchText.trimmingCharacters(in: .whitespaces)

		servers = allServers.filter { server in
			(category.map { server.server.category == $0 || server.server.category.hasPrefix("\($0)/") } ?? true) &&
				(text.isEmpty || server.name.localizedStandardContains(text) || server.server.description.localizedStandardContains(text))
		}.sorted(using: order)
	}
}

/// The servers on the local network.
@MainActor @Observable
final class LocalServers {
	private(set) var servers: [LocalServer] = []
	/// Whether it is too early to say that there are none, because only those that are there answer.
	private(set) var isSearching = true

	private static let searchTime = Duration.seconds(3)

	private let browser: any ServiceBrowser

	init(browser: any ServiceBrowser) {
		self.browser = browser
	}

	/// Keeps the list up to date until the task is cancelled.
	func update() async {
		isSearching = true

		let timer = Task {
			try await Task.sleep(for: Self.searchTime)
			isSearching = false
		}

		defer { timer.cancel() }

		for await servers in browser.servers() {
			isSearching = isSearching && servers.isEmpty
			self.servers = servers.sorted(using: KeyPathComparator(\.name, comparator: .localizedStandard))
		}
	}

	func address(of server: LocalServer) async throws -> ServerAddress {
		try await browser.address(of: server)
	}
}
