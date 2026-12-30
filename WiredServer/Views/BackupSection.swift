import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Puts the whole server into one file, and takes it back from there.
struct BackupSection: View {
	let model: ServerModel

	var body: some View {
		Section {
			VStack(alignment: .leading, spacing: 6) {
				Button("Back Up Server…") { Task { await model.backUp() } }
				SettingsNote("Settings, accounts, chat, boards, news, pictures, bans and the certificate, and also the shared files if you want. The server keeps running.")
			}

			VStack(alignment: .leading, spacing: 6) {
				Button("Restore from Backup…") { Task { await model.restore() } }
				SettingsNote("The server becomes the one of the backup, also on another Mac. You see what is in the backup before anything changes.")
			}
		} header: {
			Text("Backup")
		} footer: {
			SettingsNote("A backup has the password hashes of all accounts and the private key of the server. Keep it in a safe place.")
		}
	}
}

/// What the save panel asks besides the place.
@MainActor @Observable
final class BackupOptions {
	enum Size: Equatable {
		case unknown, counting
		case bytes(UInt64)
	}

	var includesFiles = false
	fileprivate(set) var size = Size.counting

	init(size: Size = .counting) {
		self.size = size
	}
}

struct BackupOptionsView: View {
	@Bindable var options: BackupOptions

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			Toggle(isOn: $options.includesFiles) {
				Text("Include the shared files")
			}

			Text(size)
				.font(.callout)
				.foregroundStyle(.secondary)
				.padding(.leading, 20)
		}
		.padding(12)
		.frame(width: 380, alignment: .leading)
	}

	private var size: String {
		switch options.size {
		case .unknown: String(localized: "Their size can’t be found out.")
		case .counting: String(localized: "Finding out their size…")
		case .bytes(let count): String(localized: "Their size: \(Files.formatted(count))")
		}
	}
}

/// The panels, which begin in the folder of the last backup.
@MainActor
enum BackupPanels {
	private static let folderKey = "BackupFolder"
	/// Of the application, if the system knows it already.
	private static let type = UTType(filenameExtension: Backup.pathExtension, conformingTo: .package) ?? .package

	private static var folder: URL? {
		get {
			UserDefaults.standard.string(forKey: folderKey).map { URL(filePath: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
				?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
		}
		set { UserDefaults.standard.set(newValue?.path, forKey: folderKey) }
	}

	static func placeForBackup(named name: String, sizeOfFiles: @escaping @Sendable () throws -> UInt64) async -> BackupPlace? {
		let panel = NSSavePanel(), options = BackupOptions()
		let accessory = NSHostingView(rootView: BackupOptionsView(options: options))
		let counting = Task.detached(priority: .utility) { try? sizeOfFiles() }
		let showing = Task {
			let size = await counting.value

			options.size = size.map { .bytes($0) } ?? .unknown
		}

		defer {
			counting.cancel()
			showing.cancel()
		}

		accessory.setFrameSize(accessory.fittingSize)
		panel.message = String(localized: "A backup has the password hashes of all accounts and the private key of the server. Keep it in a safe place.")
		panel.prompt = String(localized: "Back Up")
		panel.allowedContentTypes = [type]
		panel.nameFieldStringValue = name
		panel.directoryURL = folder
		panel.accessoryView = accessory

		guard let url = await choice(in: panel) else { return nil }

		folder = url.deletingLastPathComponent()

		return BackupPlace(url: url, includesFiles: options.includesFiles)
	}

	static func backupToRestore() async -> URL? {
		let panel = NSOpenPanel()

		panel.message = String(localized: "Choose the backup of a server.")
		panel.allowedContentTypes = [type]
		panel.directoryURL = folder

		return await choice(in: panel)
	}
}
