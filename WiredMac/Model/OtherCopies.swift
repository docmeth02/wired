import AppKit

/// Another copy of this application, such as the one with the name from before an update.
struct OtherCopy: Equatable {
	var url: URL

	var name: String { url.deletingPathExtension().lastPathComponent }
	var folderName: String { FileManager.default.displayName(atPath: url.deletingLastPathComponent().path) }

	/// Tells the user why it can go. Returns whether to show it in the Finder; only the user deletes applications.
	@MainActor
	func ask(because reason: String) -> Bool {
		alert(reason: reason).runModal() == .alertSecondButtonReturn
	}

	@MainActor
	func alert(reason: String) -> NSAlert {
		let alert = NSAlert()

		alert.messageText = String(localized: "“\(name)” is still in the folder “\(folderName)”")
		alert.informativeText = reason
		alert.addButton(withTitle: String(localized: "OK"))
		alert.addButton(withTitle: String(localized: "Show in Finder"))

		return alert
	}
}

/// Finds copies that an update has left behind, because the application had another name or place.
@MainActor
struct OtherCopies {
	private static let reportedKey = "ReportedCopies"

	var application = Bundle.main.bundleURL
	/// Where people keep and open applications. Copies in the Trash, in backups and in the folders of builds do no harm, and
	/// macOS asks the user before it lets an application look into those with the downloads and on the desktop.
	var folders = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
	var defaults = UserDefaults.standard
	var urls: (_ identifier: String) -> [URL] = NSWorkspace.shared.urlsForApplications(withBundleIdentifier:)

	/// Those that the user has not been told about yet, or all.
	func find(again: Bool = false) -> [OtherCopy] {
		guard !isTemporary, let bundle = Bundle(url: application), let identifier = bundle.bundleIdentifier else { return [] }

		let copies = urls(identifier).map(\.resolvedPath).filter { $0 != application.resolvedPath && isKept($0) && isReplaced($0, by: bundle) }
		let reported = defaults.stringArray(forKey: Self.reportedKey) ?? []

		if copies != reported {
			defaults.set(copies, forKey: Self.reportedKey)
		}

		return copies.filter { again || !reported.contains($0) }.map { OtherCopy(url: URL(filePath: $0)) }
	}

	/// Opened where it was downloaded or from a disk image, the application has not replaced anything yet.
	private var isTemporary: Bool {
		application.path.contains("/AppTranslocation/") || (try? application.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
	}

	private func isKept(_ path: String) -> Bool {
		folders.contains { path.hasPrefix($0.resolvedPath + "/") } && FileManager.default.fileExists(atPath: path)
	}

	/// Nobody should delete a newer version, and one with the same version and name is just the same.
	private func isReplaced(_ path: String, by bundle: Bundle) -> Bool {
		guard let version = Self.version(at: path), let ownVersion = Self.version(at: bundle.bundlePath) else { return false }

		return switch version.compare(ownVersion, options: .numeric) {
		case .orderedAscending: true
		case .orderedSame: URL(filePath: path).lastPathComponent != application.lastPathComponent
		case .orderedDescending: false
		}
	}

	/// Read from the file, because the system keeps what a bundle in this place said before.
	private static func version(at path: String) -> String? {
		NSDictionary(contentsOfFile: path + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String
	}
}

private extension URL {
	var resolvedPath: String { resolvingSymlinksInPath().path }
}
