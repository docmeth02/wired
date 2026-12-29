import Foundation
import Observation
import WiredFoundation
import WiredServerModel

/// What the server does, which is read every second.
@MainActor @Observable
final class StatusModel {
	static let interval = 1.0
	static let sampleCount = 100

	/// The amounts that the server reports.
	struct Traffic: Equatable {
		var users = 0
		var downloads = 0
		var uploads = 0
		var bytesIn: UInt64 = 0
		var bytesOut: UInt64 = 0
		var speedIn: UInt64 = 0
		var speedOut: UInt64 = 0
	}

	private(set) var isAvailable = false
	private(set) var isRunning = false
	private(set) var version = ""
	private(set) var text = ""
	private(set) var traffic = Traffic()
	private(set) var speedsIn = [UInt64](repeating: 0, count: sampleCount)
	private(set) var speedsOut = [UInt64](repeating: 0, count: sampleCount)

	@ObservationIgnored weak var model: ServerModel!
	@ObservationIgnored private var timer: Timer?
	@ObservationIgnored private let dateFormatter: WIDateFormatter = {
		let formatter = WIDateFormatter()

		formatter.timeStyle = .short
		formatter.dateStyle = .medium
		formatter.setNaturalLanguageStyle(WIDateFormatterNormalNaturalLanguageStyle)

		return formatter
	}()

	static func size(_ bytes: UInt64) -> String {
		NSString.humanReadableStringForSize(inBytes: bytes)
	}

	func start() {
		updateVersion()

		timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
			MainActor.assumeIsolated { self?.update() }
		}
		update()
	}

	private func updateVersion() {
		let server = WCServer.shared()!
		let path = server.executablePath()!
		let version = server.version() ?? ""

		isAvailable = !version.isEmpty

		if isAvailable {
			self.version = version
		} else if !FileManager.default.fileExists(atPath: path) {
			self.version = String(localized: "Wired Classic server at \(path) not found")
		} else {
			self.version = String(localized: "Wired Classic server at \(path) is not executable")
		}
	}

	func update() {
		let server = WCServer.shared()!
		let running = server.isRunning()

		if running != isRunning {
			isRunning = running
			model.config.updateCertificate()
		}

		let status = running ? server.status() as? [String] : nil

		updateText(status)
		updateTraffic(status)
	}

	private func updateText(_ status: [String]?) {
		let server = WCServer.shared()!
		let text: String

		if !isAvailable {
			text = String(localized: "Wired Classic is not available")
		} else if !isRunning {
			text = server.administratorNameWithoutPassword() != nil ?
				String(localized: "Wired Classic needs an administrator password before it can start") : String(localized: "Wired Classic is not running")
		} else if let status {
			let date = dateFormatter.string(from: Date(timeIntervalSince1970: (status[0] as NSString).doubleValue))

			text = String(localized: "Wired Classic is running since \(date) on port \(String(server.port()))")
		} else {
			text = String(localized: "Wired Classic is running")
		}

		if text != self.text {
			self.text = text
		}
	}

	private func updateTraffic(_ status: [String]?) {
		func number(_ index: Int) -> UInt64 {
			status.map { UInt64(max(($0[index] as NSString).longLongValue, 0)) } ?? 0
		}

		var new = Traffic(users: Int(number(1)), downloads: Int(number(3)), uploads: Int(number(5)), bytesIn: number(8), bytesOut: number(7))

		if traffic.bytesIn > 0, new.bytesIn > traffic.bytesIn {
			new.speedIn = UInt64(Double(new.bytesIn - traffic.bytesIn) / Self.interval)
		}

		if traffic.bytesOut > 0, new.bytesOut > traffic.bytesOut {
			new.speedOut = UInt64(Double(new.bytesOut - traffic.bytesOut) / Self.interval)
		}

		traffic = new
		speedsIn = Array(speedsIn.dropFirst()) + [new.speedIn]
		speedsOut = Array(speedsOut.dropFirst()) + [new.speedOut]
	}

	func stop() {
		timer?.invalidate()
	}
}
