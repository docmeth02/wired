import AppKit

/// Which application the system opens for a kind of link. Tests must not change it.
@MainActor
protocol LinkHandlers {
	/// The bundle identifier of the application.
	func handler(of scheme: String) -> String?
	func makeThisHandler(of scheme: String) async throws
}

struct SystemLinkHandlers: LinkHandlers {
	func handler(of scheme: String) -> String? {
		URL(string: "\(scheme)://localhost").flatMap(NSWorkspace.shared.urlForApplication(toOpen:)).flatMap(Bundle.init(url:))?.bundleIdentifier
	}

	func makeThisHandler(of scheme: String) async throws {
		try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
	}
}

extension LinkHandlers {
	/// Both clients can open the links, and the system would choose one of them. Any other application keeps them.
	func takeLinksFromOldClient() async {
		for service in ServerAddress.Service.allCases where handler(of: service.rawValue) == InstalledOldClient.identifier {
			do {
				try await makeThisHandler(of: service.rawValue)
			} catch {
				NSLog("Could not become the application for %@ links: %@", service.rawValue, error.localizedDescription)
			}
		}
	}
}
