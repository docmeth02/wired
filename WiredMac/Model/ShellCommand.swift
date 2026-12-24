import Foundation

/// Runs what the user types after /exec.
enum ShellCommand {
	private static let timeLimit = 5.0
	private static let byteLimit = 1024 * 1024
	private static let path = "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin"

	/// Returns the output, or as much as there is until a limit is reached.
	static func output(of command: String) async throws -> String {
		try await runInThread {
			let process = Process()
			let output = Pipe()

			process.executableURL = URL(filePath: "/bin/sh")
			process.arguments = ["-c", command]
			process.environment = ProcessInfo.processInfo.environment.merging(["PATH": path]) { $1 }
			process.standardInput = FileHandle.nullDevice
			process.standardOutput = output
			process.standardError = output
			try process.run()

			let data = read(from: output.fileHandleForReading.fileDescriptor)

			process.terminate()

			return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
		}
	}

	/// Programs that the shell has started may keep the pipe open, so this doesn't wait for its end.
	private static func read(from descriptor: Int32) -> Data {
		let deadline = Date.now + timeLimit
		var data = Data()
		var buffer = [UInt8](repeating: 0, count: 16 * 1024)

		while data.count < byteLimit {
			var poll = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
			let remaining = max(0, deadline.timeIntervalSinceNow)

			guard Darwin.poll(&poll, 1, Int32(remaining * 1000)) > 0 else { break }

			let count = Darwin.read(descriptor, &buffer, buffer.count)

			guard count > 0 else { break }

			data += buffer.prefix(count)
		}

		return data
	}
}
