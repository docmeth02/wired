import Foundation
import Network

/// An invitation code and the server that it is for, as somebody sends them to somebody else.
struct Invitation: Equatable, Sendable {
	private static let queryName = "invite"
	/// What is longer is no code.
	private static let maximumLength = 40
	/// The first version that can create accounts.
	private static let minimumVersion = "2.1"
	private static let downloads = "https://github.com/docmeth02/wired/releases"

	let address: ServerAddress
	/// As the link has it. Only the form for a new account checks whether it can be a code.
	let code: String

	init(address: ServerAddress, code: String) {
		self.address = address
		self.code = code
	}

	/// Reads a link such as "wired://harbor.example.com/?invite=…". Everything else in it is ignored, also a login.
	init?(_ link: String) {
		let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
		let link = text.contains("://") ? text : "\(ServerAddress.Service.server.rawValue)://\(text)"

		guard Self.hasClearHost(link), var components = URLComponents(string: link),
			let code = components.queryItems?.first(where: { $0.name == Self.queryName })?.value?.prefix(Self.maximumLength), !code.allSatisfy(\.isWhitespace) else { return nil }

		(components.user, components.password) = (nil, nil)

		// The host must stay the same when somebody writes and reads it again.
		guard let address = components.string.flatMap({ ServerAddress($0) }), ServerAddress(address.url)?.key == address.key,
			ServerAddress(address.displayName)?.key == address.key else { return nil }

		self.init(address: address, code: String(code).printableLine)
	}

	/// Whether the host is only made of letters, digits, hyphens and underscores between full stops, or a number. Others, such as
	/// "harbor%40evil.example.com" or "harbor①.example.com", are another host in some versions of the system. So this reads the link itself.
	private static func hasClearHost(_ link: String) -> Bool {
		guard let start = link.range(of: "://")?.upperBound else { return false }

		let authority = link[start...].prefix { !"/?#".contains($0) }
		let host = authority.split(separator: "@", omittingEmptySubsequences: false).last ?? ""

		if host.first == "[" {
			return IPv6Address(String(host.dropFirst().prefix { !"]%".contains($0) })) != nil
		}

		guard let name = host.prefix(while: { $0 != ":" }).removingPercentEncoding else { return false }

		return name.precomposedStringWithCompatibilityMapping == name && name.unicodeScalars.allSatisfy { scalar in
			switch scalar.properties.generalCategory {
			case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark, .spacingMark, .decimalNumber: true
			default: ".-_".unicodeScalars.contains(scalar)
			}
		}
	}

	var link: String {
		var components = URLComponents(string: address.url)

		components?.queryItems = [URLQueryItem(name: Self.queryName, value: code)]

		return components?.string ?? address.url
	}

	/// What the user can send to somebody. If others can't use the address, there is a gap for the right one instead of it.
	func text(serverName: String, expires: Date) -> String {
		let button = String(localized: "Create an Account…")
		let isLocal = address.isLocal

		return [
			String(localized: "You are invited to the server “\(serverName)”. To create an account, you need Wired Classic \(Self.minimumVersion) or later. You can download it here: \(Self.downloads)"),
			isLocal ? nil : String(localized: "Open this link: \(link)"),
			isLocal ? String(localized: "Enter the address on the start page, choose “\(button)” and enter the code:") :
				String(localized: "If the link does not work, enter the address on the start page, choose “\(button)” and enter the code:"),
			[
				String(localized: "Address: \(isLocal ? String(localized: "[address of the server]") : address.displayName)"),
				String(localized: "Invitation code: \(InvitationCode.grouped(code))"),
			].joined(separator: "\n"),
			String(localized: "The code creates one account, and is valid until \(expires.fullDescription)."),
		].compactMap(\.self).joined(separator: "\n\n")
	}
}
