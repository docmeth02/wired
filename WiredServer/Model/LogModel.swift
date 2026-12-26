import AppKit
import Observation
import WiredServerModel

/// The end of the log of the server, which grows as the server writes it.
@MainActor @Observable
final class LogModel {
	private static let interval = 0.5
	private static let initialBytes: UInt64 = 64 * 1024
	private static let maximumLength = 1024 * 1024

	/// The text view shows this; `revision` tells it that there is more.
	@ObservationIgnored let text = NSTextStorage()
	private(set) var revision = 0

	@ObservationIgnored private var path = ""
	@ObservationIgnored private var file: FileHandle?
	@ObservationIgnored private var inode: ino_t = 0
	/// Bytes of a line that is not complete yet.
	@ObservationIgnored private var buffer = Data()
	@ObservationIgnored private var timer: Timer?

	func start() {
		open()

		timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
			MainActor.assumeIsolated { self?.read() }
		}
	}

	func stop() {
		timer?.invalidate()
	}

	/// Shows the file that the settings name.
	func open() {
		path = WCSettings.shared().logFile()
		text.setAttributedString(NSAttributedString())
		append(String(localized: "===== Displaying \(path) =====") + "\n")
		openFile()
		read()
	}

	private func openFile() {
		var info = stat()

		file = FileHandle(forReadingAtPath: path)
		buffer = Data()

		guard let file, fstat(file.fileDescriptor, &info) == 0, let size = try? file.seekToEnd() else { return }

		inode = info.st_ino

		if size <= Self.initialBytes {
			try? file.seek(toOffset: 0)

			return
		}

		// Begin with a whole line.
		let start = size - Self.initialBytes

		try? file.seek(toOffset: start)

		let data = (try? file.readToEnd()) ?? Data()

		if let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
			try? file.seek(toOffset: start + UInt64(newline - data.startIndex) + 1)
		}
	}

	func read() {
		var info = stat()

		// The server creates the file, and rewrites it when its length is limited.
		guard stat(path, &info) == 0 else { return }

		if file == nil || info.st_ino != inode || info.st_size < off_t((try? file?.offset()) ?? 0) {
			openFile()
		}

		buffer.append((try? file?.readToEnd()) ?? Data())

		guard let newline = buffer.lastIndex(of: UInt8(ascii: "\n")) else { return }

		let lines = String(data: buffer[...newline], encoding: .utf8)

		buffer = Data(buffer[buffer.index(after: newline)...])
		lines.map(append)
	}

	private func append(_ string: String) {
		text.append(NSAttributedString(string: string, attributes: [
			.font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
			.foregroundColor: NSColor.textColor,
		]))

		if text.length > Self.maximumLength {
			text.deleteCharacters(in: NSRange(location: 0, length: text.length - Self.maximumLength))
		}

		revision += 1
	}
}
