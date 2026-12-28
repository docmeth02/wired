import AppKit
import Observation

/// The settings of a server, and what the user has changed of them but not saved.
@MainActor @Observable
final class ServerConfiguration {
	typealias Key = ServerSetting.Key

	/// What a field shows. Most settings with a limit have a value for none, which is not the same as an empty field.
	enum Entry: Equatable {
		case off
		case text(String)
	}

	enum BannerChange: Equatable {
		case unchanged
		case new(Data)
		case removed
	}

	/// More than any server has.
	private static let checkDelay = Duration.milliseconds(300)
	private static let maximumCount = 200
	private static let maximumBannerBytes = 49152

	private(set) var settings: [ServerSetting] = []
	private(set) var file: ConfigurationFile?
	private(set) var isLoading = false
	/// Whether the last attempt to load them has failed.
	private(set) var hasFailed = false
	private(set) var isSaving = false
	/// Only what differs from the server.
	private(set) var entries: [Key: Entry] = [:]
	private(set) var bannerChange = BannerChange.unchanged
	/// Those that somebody else has changed while the user had something else in the field.
	private(set) var changedByOthers: Set<Key> = []
	/// What happens if the user goes on with saving.
	var question: [String]?
	/// Why the server didn't take a value.
	private var refusals: [Key: String] = [:]

	@ObservationIgnored private weak var session: Session?
	private let alerts: AlertQueue
	@ObservationIgnored private var loading: Task<Void, Never>?
	/// Looks whether the server has read its file.
	@ObservationIgnored private var checking: Task<Void, Never>?
	/// What was listed so far, while the list is being loaded.
	@ObservationIgnored private var loaded: [ServerSetting] = []
	/// A value from the event log that the user wants to have again, as soon as the settings are loaded.
	@ObservationIgnored private var restored: (key: Key, value: String)?
	/// The settings of which the server says next that this user has changed them.
	@ObservationIgnored private var savedKeys: Set<Key> = []

	init(session: Session, alerts: AlertQueue) {
		self.session = session
		self.alerts = alerts
	}

	var canLoad: Bool {
		session.map { $0.isConnected && $0.canChangeSettings } == true
	}

	// MARK: - Settings

	func setting(_ key: Key) -> ServerSetting? {
		settings.first { $0.key == key }
	}

	/// One that can be changed here.
	private func editable(_ key: Key) -> ServerSetting? {
		setting(key).flatMap { $0.isFixed || key.format == nil ? nil : $0 }
	}

	/// Those that no field is for. A server can also have some that this version doesn't know.
	var others: [ServerSetting] {
		settings.filter { $0.key?.format == nil }
	}

	/// Whether the server can't save anything at the moment.
	var isLocked: Bool {
		file == .unwritable || file == .changed
	}

	func rightsChanged() {
		guard session?.canChangeSettings != true else { return }

		loading?.cancel()
		checking?.cancel()
		(isLoading, hasFailed, settings, file, question, restored) = (false, false, [], nil, nil, nil)
		revert()
	}

	/// Loads the settings, and keeps what the user has changed. Another call begins anew.
	func load() {
		guard canLoad else { return }

		isLoading = true
		loaded = []
		loading?.cancel()
		loading = Task {
			do {
				try await session?.perform([.settings]) { message in
					switch message {
					case .setting(let setting): Self.put(setting, into: &self.loaded)
					case .commandEnded(_, nil, _, _, _, _, let summary): self.file = summary?.file
					default: break
					}
				}

				guard !Task.isCancelled else { return }

				loaded.forEach(noteChange)
				settings = loaded
				dropUnneededEntries()
				enterRestoredValue()
				hasFailed = false
			} catch {
				guard !Task.isCancelled else { return }

				(hasFailed, restored) = (true, nil)

				// The page itself shows that the connection is lost, or the right: after another connection, the server
				// only tells later that it is gone.
				if !(error is LinkError), (error as? ServerError)?.code != .permissionDenied {
					alerts.show(error, of: session?.name)
				}
			}

			isLoading = false
		}
	}

	/// Somebody has changed a setting, or this user.
	func receive(_ setting: ServerSetting) {
		guard session?.canChangeSettings == true else { return }

		if setting.key == .banner {
			session?.loadBanner()

			if bannerChange != .unchanged, !savedKeys.contains(.banner) {
				changedByOthers.insert(.banner)
			}
		}

		checkFile()

		if isLoading {
			Self.put(setting, into: &loaded)
		}

		// The page may never have been open.
		if !settings.isEmpty {
			noteChange(setting)
			Self.put(setting, into: &settings)
			dropUnneededEntries()
		}
	}

	/// Values of other settings can follow at once. Whoever has read them can also write them.
	private func checkFile() {
		checking?.cancel()
		checking = Task {
			if (try? await Task.sleep(for: Self.checkDelay)) != nil, !Task.isCancelled, isLocked {
				load()
			}
		}
	}

	private static func put(_ setting: ServerSetting, into settings: inout [ServerSetting]) {
		if let index = settings.firstIndex(where: { $0.name == setting.name }) {
			settings[index] = setting
		} else if settings.count < maximumCount {
			settings.append(setting)
		}
	}

	private func noteChange(_ setting: ServerSetting) {
		if let key = setting.key, entries[key] != nil, !savedKeys.contains(key), let old = editable(key), old.value != setting.value {
			changedByOthers.insert(key)
		}
	}

	private func dropUnneededEntries() {
		for (key, entry) in entries where editable(key).map({ $0.entry == entry }) ?? true {
			forget(key)
		}
	}

	private func forget(_ key: Key) {
		entries[key] = nil
		refusals[key] = nil
		changedByOthers.remove(key)

		if key == .banner {
			bannerChange = .unchanged
		}
	}

	// MARK: - Editing

	func entry(_ key: Key) -> Entry {
		entries[key] ?? setting(key)?.entry ?? .off
	}

	func set(_ entry: Entry, for key: Key) {
		guard entry != self.entry(key) else { return }

		refusals[key] = nil

		if entry == editable(key)?.entry {
			forget(key)
		} else {
			entries[key] = entry
		}
	}

	/// The text of a field, which is empty for no limit.
	func text(_ key: Key) -> String {
		if case .text(let text) = entry(key) { text } else { "" }
	}

	func setText(_ text: String, for key: Key) {
		set(text.isEmpty && key.format?.isOffWhenEmpty == true ? .off : .text(text), for: key)
	}

	func isOn(_ key: Key) -> Bool {
		entry(key) != .off
	}

	/// Switches something on with the value of the server, or a proposed one if it is off there as well.
	func setOn(_ isOn: Bool, for key: Key) {
		guard isOn != self.isOn(key) else { return }

		let current = editable(key)?.entry ?? .off

		set(isOn ? current == .off ? .text(key.proposal) : current : .off, for: key)
	}

	func setBanner(_ image: NSImage) {
		if let data = image.bannerData(maximumBytes: Self.maximumBannerBytes) {
			bannerChange = .new(data)
			refusals[.banner] = nil
		}
	}

	func removeBanner() {
		if session?.banner == nil {
			forget(.banner)
		} else {
			bannerChange = .removed
			refusals[.banner] = nil
		}
	}

	/// Enters a value that a setting had before. The user still has to save it.
	func restore(_ value: String, for key: Key) {
		restored = (key, value)
		load()
	}

	private func enterRestoredValue() {
		if let (key, value) = restored, let format = key.format, editable(key) != nil {
			set(format.entry(of: value), for: key)
		}

		restored = nil
	}

	/// Shows the value of the server again.
	func revert(_ key: Key) {
		forget(key)
	}

	func revert() {
		(entries, bannerChange, refusals, changedByOthers) = ([:], .unchanged, [:], [])
	}

	var hasChanges: Bool {
		!entries.isEmpty || bannerChange != .unchanged
	}

	/// What is wrong with a value that the user has changed.
	func problem(_ key: Key) -> String? {
		if let entry = entries[key], let problem = key.format?.problem(entry) {
			problem
		} else {
			refusals[key]
		}
	}

	// MARK: - Saving

	var canSave: Bool {
		canLoad && !isSaving && hasChanges && !isLocked && entries.allSatisfy { $0.key.format?.problem($0.value) == nil }
	}

	/// Saves all changes, or none of them. Asks first if something would be deleted or everybody could get an account.
	func save() {
		guard canSave else { return }

		let consequences = Key.allCases.compactMap { key -> String? in
			guard let entry = entries[key], let setting = editable(key), let value = key.format?.value(of: entry) else { return nil }

			return setting.consequence(of: value)
		}

		if consequences.isEmpty {
			saveAnyway()
		} else {
			question = consequences
		}
	}

	func saveAnyway() {
		guard canSave else { return }

		var values: [String: String] = [:]

		for (key, entry) in entries {
			values[key.rawValue] = key.format?.value(of: entry)
		}

		switch bannerChange {
		case .unchanged: break
		case .new(let data): values[Key.banner.rawValue] = data.base64EncodedString()
		case .removed: values[Key.banner.rawValue] = ""
		}

		refusals = [:]
		savedKeys = Set(values.keys.compactMap(Key.init))
		isSaving = true

		Task {
			do {
				try await session?.perform([.setSettings(values)]) { _ in }

				// Nothing can be edited meanwhile.
				revert()
			} catch {
				show(error, sent: values)
			}

			savedKeys = []
			isSaving = false
		}
	}

	private static func reason(of error: ServerError, for key: Key) -> String? {
		switch error.code {
		case .notFound: String(localized: "The server has no such group.")
		case .permissionDenied where key == .newAccountsGroup || key == .newAccounts:
			String(localized: "New accounts would have more rights than you, so you can't choose this.")
		case .permissionDenied: String(localized: "This can't be changed from here.")
		case .contentRefused: String(localized: "The server doesn't accept this value.")
		case .commandFailed: failure
		default: error.failureReason
		}
	}

	/// If the file is not the reason.
	private static var failure: String {
		String(localized: "The server could not change the settings. Its log says why.")
	}

	private func show(_ error: any Error, sent: [String: String]) {
		if let file = (error as? ServerError)?.file {
			self.file = file

			// The page itself says what to do.
			if file != .writable { return }
		}

		if let error = error as? ServerError, let name = error.setting, sent[name] != nil, let key = Key(rawValue: name) {
			refusals[key] = Self.reason(of: error, for: key)
		} else if let error = error as? ServerError, error.code == .commandFailed, let session {
			let title = error.localizedDescription

			alerts.show(.failure(AlertQueue.Failure(title: String(localized: "\(session.name): \(title)"), message: Self.failure)))
		} else if !(error is LinkError) {
			alerts.show(error, of: session?.name)
		}
	}
}

private extension NSImage {
	/// A PNG for the server. One with the pixels of a Retina display can be too large.
	func bannerData(maximumBytes: Int) -> Data? {
		let image = scaledToBanner

		guard let data = image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:]) else { return nil }

		if data.count <= maximumBytes { return data }

		guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width), pixelsHigh: Int(image.size.height),
			bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
			let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

		NSGraphicsContext.saveGraphicsState()
		NSGraphicsContext.current = context
		image.draw(in: NSRect(origin: .zero, size: image.size))
		NSGraphicsContext.restoreGraphicsState()

		return bitmap.representation(using: .png, properties: [:]).flatMap { $0.count <= maximumBytes ? $0 : nil }
	}
}
