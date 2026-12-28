import Foundation

extension ServerSetting {
	/// How the page shows a setting that can be changed, and what the server takes for it.
	enum Format {
		/// What 0 means for a number.
		enum Zero {
			/// It is not allowed.
			case none
			/// There is no limit, and nothing is in the field.
			case empty
			/// It is switched off.
			case switched
		}

		case line(maximumBytes: Int)
		/// The unit of the field, and what is allowed in the unit of the server.
		case number(unit: Decimal, ClosedRange<Decimal>, zero: Zero)
		/// One of several values, which are not checked.
		case choice
		case flag
		/// Shown as an image.
		case banner
	}

	/// What the fields show for the value that is in effect.
	var entry: ServerConfiguration.Entry {
		key?.format?.entry(of: value) ?? .text(value.printableLine)
	}
}

extension ServerSetting.Key {
	private static let highestNumber = Decimal(UInt32.max)
	/// In bytes, more than any disk has.
	private static let highestSize = Decimal(string: "1000000000000000")!
	private static let kilobyte = Decimal(1024), megabyte = Decimal(1_000_000), minute = Decimal(60), day = Decimal(86400)

	/// `nil` for a setting that can only be read.
	var format: ServerSetting.Format? {
		switch self {
		case .name: .line(maximumBytes: 200)
		case .description: .line(maximumBytes: 1000)
		case .banner: .banner
		case .idleTime: .number(unit: Self.minute, 60...Self.highestNumber, zero: .none)
		case .banTime: .number(unit: Self.minute, 60...2_592_000, zero: .none)
		case .newAccounts, .newAccountsGroup, .connectsTime, .indexTime: .choice
		case .historyTime: .number(unit: Self.day, Self.day...Self.highestNumber, zero: .switched)
		case .historySize: .number(unit: Self.megabyte, Self.megabyte...Self.highestSize, zero: .none)
		case .newsLimit: .number(unit: 1, 1...Self.highestNumber, zero: .switched)
		case .pictures, .attachments: .flag
		case .pictureSize: .number(unit: Self.megabyte, 1...100_000_000, zero: .none)
		case .messagePictures: .number(unit: 1, 1...16, zero: .none)
		case .pictureSpace: .number(unit: Self.megabyte, Self.megabyte...Self.highestSize, zero: .switched)
		case .totalDownloads, .totalUploads, .clientDownloads, .clientUploads: .number(unit: 1, 1...Self.highestNumber, zero: .empty)
		case .downloadSpeed, .uploadSpeed: .number(unit: Self.kilobyte, Self.kilobyte...Self.highestNumber, zero: .empty)
		default: nil
		}
	}

	/// What the field shows when something is switched on that was off.
	var proposal: String {
		switch self {
		case .historyTime: "7"
		case .newsLimit: "100"
		case .pictureSpace: "1000"
		default: "1"
		}
	}
}

extension ServerSetting.Format {
	typealias Entry = ServerConfiguration.Entry

	var isOffWhenEmpty: Bool {
		if case .number(_, _, .empty) = self { true } else { false }
	}

	func entry(of value: String) -> Entry {
		switch self {
		case .line: .text(value.printableLine)
		case .number(let unit, _, let zero):
			if let number = value.serverNumber {
				number == 0 && zero != .none ? .off : .text((number / unit).fieldText)
			} else {
				.text(value.printableLine)
			}
		case .choice, .banner: .text(value)
		case .flag: value == "1" ? .text("1") : .off
		}
	}

	/// For the server, or `nil` if it wouldn't take it.
	func value(of entry: Entry) -> String? {
		guard case .text(let text) = entry else { return "0" }

		switch self {
		case .line(let maximumBytes):
			let line = text.printableLine.trimmingCharacters(in: .whitespaces)

			return line.utf8.count <= maximumBytes ? line : nil
		case .number(let unit, let range, _):
			guard var number = Decimal(fieldText: text).map({ $0 * unit }) else { return nil }

			var rounded = Decimal()

			NSDecimalRound(&rounded, &number, 0, .plain)

			return range.contains(rounded) && (unit != 1 || rounded == number) ? "\(rounded)" : nil
		case .choice, .banner, .flag: return text
		}
	}

	func problem(_ entry: Entry) -> String? {
		guard value(of: entry) == nil else { return nil }

		guard case .number(let unit, let range, _) = self else { return String(localized: "This text is too long.") }

		var (lowest, highest) = (range.lowerBound / unit, range.upperBound / unit)
		var (lowestShown, highestShown) = (Decimal(), Decimal())

		NSDecimalRound(&lowestShown, &lowest, 3, .up)
		NSDecimalRound(&highestShown, &highest, 0, .down)

		return String(localized: "Enter a number from \(lowestShown.formatted()) to \(highestShown.formatted()).")
	}
}

private extension String {
	/// A number as the servers write it.
	var serverNumber: Decimal? {
		isNumber && utf8.count <= 20 ? Decimal(string: self) : nil
	}
}

private extension Decimal {
	private static let format = FormatStyle.number.grouping(.never).precision(.fractionLength(0...3)).locale(Locale(identifier: "en_US_POSIX"))
	private static var separator: String { Locale.current.decimalSeparator ?? "." }

	/// Without anything between the thousands, which is hard to edit.
	var fieldText: String {
		formatted(Self.format).replacing(".", with: Self.separator)
	}

	/// What separates thousands is refused, as it could be meant as a decimal separator.
	init?(fieldText: String) {
		let parts = fieldText.trimmingCharacters(in: .whitespaces).components(separatedBy: Self.separator)

		guard parts.count <= 2, fieldText.utf8.count <= 20, parts.allSatisfy(\.isNumber) else { return nil }

		self.init(string: parts.joined(separator: "."), locale: Locale(identifier: "en_US_POSIX"))
	}
}

// MARK: - Descriptions

extension ServerSetting {
	/// What is deleted, or who gets in, if the setting gets this value. `nil` if nothing like this happens.
	func consequence(of newValue: String) -> String? {
		switch key {
		case .newAccounts:
			newValue == "open" ? String(localized: "Everybody can create an account without a code or an approval.") : nil
		case .historyTime where isLower(newValue):
			newValue == "0" ? String(localized: "The stored chat will be deleted.")
				: String(localized: "Chat older than \(Self.duration(ofSeconds: newValue)) will be deleted.")
		case .historySize where isLower(newValue):
			String(localized: "If the stored chat needs more than \(Self.size(newValue)), the oldest part will be deleted.")
		case .connectsTime where isLower(newValue):
			newValue == "0" ? String(localized: "The list of the last connects will be deleted.")
				: String(localized: "Logins older than \(Self.duration(ofHours: newValue)) will be deleted.")
		case .newsLimit where isLower(newValue, zeroIsUnlimited: true):
			String(localized: "If there are more than \(newValue) entries in the news, the oldest will be deleted.")
		case .pictureSpace where isLower(newValue, zeroIsUnlimited: true):
			String(localized: "If all pictures need more than \(Self.size(newValue)), the oldest will be deleted.")
		case .attachments where value != "0" && newValue == "0":
			String(localized: "The public pictures will be deleted from the files folder.")
		default: nil
		}
	}

	/// A value that is no number counts as the highest one.
	private func isLower(_ newValue: String, zeroIsUnlimited: Bool = false) -> Bool {
		func number(_ value: String) -> Decimal {
			let number = value.serverNumber ?? .greatestFiniteMagnitude

			return zeroIsUnlimited && number == 0 ? .greatestFiniteMagnitude : number
		}

		return number(newValue) < number(value)
	}

	static func size(_ value: String) -> String {
		(UInt64(value) ?? 0).byteDescription
	}

	static func duration(ofSeconds value: String) -> String {
		Duration.seconds(UInt32(value) ?? 0).wideDescription
	}

	/// For how long something is kept.
	static func duration(ofHours value: String) -> String {
		guard let hours = UInt32(value) else { return value == "unlimited" ? String(localized: "Forever") : value.printableLine }

		return hours == 0 ? String(localized: "Never") : Duration.seconds(Int64(hours) * 3600).wideDescription
	}

	/// The value in words.
	var valueDescription: String {
		key?.description(of: value) ?? value.printableLine
	}

	var title: String {
		key?.title ?? name
	}
}

extension ServerSetting.Key {
	/// A value of this setting in words.
	func description(of value: String) -> String {
		switch self {
		case .pictures, .attachments, .zeroconf, .legacyTLS, .showsAddresses, .showsDotFiles, .showsInvisibleFiles, .register:
			return value == "1" ? String(localized: "right.yes") : String(localized: "right.no")
		case .loginTimeout, .idleTime, .banTime: return ServerSetting.duration(ofSeconds: value)
		case .historyTime: return value == "0" ? String(localized: "Never") : ServerSetting.duration(ofSeconds: value)
		case .eventsTime, .connectsTime: return ServerSetting.duration(ofHours: value)
		case .historySize, .pictureSize: return ServerSetting.size(value)
		case .pictureSpace: return value == "0" ? String(localized: "No limit") : ServerSetting.size(value)
		case .newsLimit, .totalDownloads, .totalUploads, .clientDownloads, .clientUploads:
			return value == "0" ? String(localized: "No limit") : value.printableLine
		case .downloadSpeed, .uploadSpeed: return value == "0" ? String(localized: "No limit") : Double(value)?.speedDescription ?? value.printableLine
		case .bandwidth: return Double(value)?.speedDescription ?? value.printableLine
		case .indexTime:
			return switch value {
			case "0": String(localized: "manually")
			case "3600": String(localized: "every hour")
			case "86400": String(localized: "every day")
			default: ServerSetting.duration(ofSeconds: value)
			}
		case .newAccounts:
			return switch value {
			case "invite": String(localized: "With an invitation code")
			case "approval": String(localized: "With an approval or a code")
			case "open": String(localized: "Without a code")
			case "off": String(localized: "Never")
			default: value.printableLine
			}
		case .searchMethod where value == "index": return String(localized: "Indexed")
		case .searchMethod where value == "live": return String(localized: "Live")
		case .tracker:
			let trackers = value.split(separator: "\u{1D}").map { String($0).printableLine }

			return trackers.isEmpty ? String(localized: "No trackers") : trackers.joined(separator: "\n")
		default: return value.isEmpty ? String(localized: "None") : value.printableLine
		}
	}

	/// The name of the setting where nothing else says what it is about.
	var title: String {
		switch self {
		case .name: String(localized: "Name of the server")
		case .description: String(localized: "Description of the server")
		case .banner: String(localized: "Banner")
		case .idleTime: String(localized: "Time until users are idle")
		case .banTime: String(localized: "Duration of a ban")
		case .newAccounts: String(localized: "Users can create an account")
		case .newAccountsGroup: String(localized: "Group for new accounts")
		case .historyTime: String(localized: "Store the public chat")
		case .historySize: String(localized: "Size of the stored chat")
		case .connectsTime: String(localized: "Keep logins")
		case .newsLimit: String(localized: "Number of news entries")
		case .pictures: String(localized: "Users of new clients can send pictures")
		case .pictureSize: String(localized: "Size of a picture")
		case .messagePictures: String(localized: "Pictures in a message")
		case .pictureSpace: String(localized: "Size of all pictures")
		case .attachments: String(localized: "Put public pictures into the files folder")
		case .indexTime: String(localized: "Index")
		case .totalDownloads: String(localized: "Downloads in total")
		case .totalUploads: String(localized: "Uploads in total")
		case .clientDownloads: String(localized: "Downloads per client")
		case .clientUploads: String(localized: "Uploads per client")
		case .downloadSpeed: String(localized: "Total download speed")
		case .uploadSpeed: String(localized: "Total upload speed")
		case .port: String(localized: "Port")
		case .totalConnections: String(localized: "Connections in total")
		case .clientConnections: String(localized: "Connections per address")
		case .loginTimeout: String(localized: "Time to log in")
		case .zeroconf: String(localized: "Use Bonjour")
		case .legacyTLS: String(localized: "Let old clients connect (TLS 1.0 and 1.1)")
		case .showsAddresses: String(localized: "Everybody can see the addresses of others")
		case .showsDotFiles: String(localized: "Show dot files")
		case .showsInvisibleFiles: String(localized: "Show invisible files")
		case .ignoreExpression: String(localized: "Hidden files")
		case .attachmentsFolder: String(localized: "Folder of public pictures")
		case .searchMethod: String(localized: "Search")
		case .register: String(localized: "Register with trackers")
		case .tracker: String(localized: "Trackers")
		case .url: String(localized: "Server URL")
		case .bandwidth: String(localized: "Bandwidth")
		case .eventsTime: String(localized: "Keep events")
		}
	}
}

private extension Duration {
	/// "7 days", or "36 hours" for less than three days.
	var wideDescription: String {
		let units: Set<UnitsFormatStyle.Unit> = self < .seconds(72 * 3600) ? [.hours, .minutes, .seconds] : [.days, .hours]

		return formatted(.units(allowed: units, width: .wide))
	}
}
