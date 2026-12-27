import Foundation

/// A link in a profile, with the name that its owner has given it.
struct ProfileLink: Equatable, Sendable {
	var name: String
	var address: LinkAddress
}

/// What a member tells about themselves, and the server about the account.
struct MemberProfile: Equatable, Sendable {
	static let maximumLinks = 5
	/// In bytes.
	static let maximumTextLength = 8192
	static let maximumNameLength = 200

	var login: String
	var text = FormattedText()
	/// The data of a picture, which has not been checked.
	var image: Data?
	var links: [ProfileLink] = []
	/// When the account was created, if the server knows it.
	var since: Date?
	/// When the member was there the last time, for those who may know it.
	var seen: Date?
	/// Whether the member is not listed among the last connects. Only the own profile tells it.
	var isHidden: Bool?

	init(login: String) {
		self.login = login
	}

	init(_ fields: Fields) throws {
		guard !fields[0].isEmpty else { throw MalformedMessage() }

		let attributes = fields.attributes(from: 1)

		login = fields.shortLine(0)
		text = FormattedText(received: (attributes["text"] ?? "").prefix(bytes: Self.maximumTextLength), style: attributes["style"])
		image = attributes["image"].flatMap { Data(base64Encoded: $0) }.flatMap { $0.isEmpty ? nil : $0 }
		links = (attributes["links"] ?? "").split(separator: "\u{1D}").prefix(Self.maximumLinks).compactMap { link in
			let parts = link.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init)

			guard parts.count >= 2, let address = LinkAddress(parts[1]) else { return nil }

			let name = parts[0].prefix(bytes: Self.maximumNameLength).printableLine

			return ProfileLink(name: name.isEmpty ? address.shownString : name, address: address)
		}
		since = attributes.date("since")
		seen = attributes.date("seen")
		isHidden = attributes.flag("hidden")
	}
}

/// What a member changes in the own profile. What is `nil` stays.
struct ProfileChanges: Equatable, Sendable {
	var text: FormattedText?
	/// Empty data removes the picture.
	var image: Data?
	var links: [ProfileLink]?
	var isHidden: Bool?

	var isEmpty: Bool { self == ProfileChanges() }

	var attributes: [String] {
		var result: [String] = []

		if let text = text?.plain() {
			result.append("text=\(text.string)")

			if !text.attribute.isEmpty {
				result.append("style=\(text.attribute)")
			}
		}

		if let image {
			result.append("image=\(image.base64EncodedString())")
		}

		if let links {
			result.append("links=" + links.map { "\($0.name.plainLine)\u{1E}\($0.address.string)" }.joined(separator: "\u{1D}"))
		}

		return result + (isHidden.map { ["hidden=\($0 ? 1 : 0)"] } ?? [])
	}
}

/// A login on the server.
struct Connect: Equatable, Sendable {
	var date: Date
	var nick: String
	var login: String
	var isMember: Bool?

	init(_ fields: Fields) throws {
		guard let date = fields.date(0) else { throw MalformedMessage() }

		self.date = date
		nick = fields.shortLine(1)
		login = fields.shortLine(2)
		isMember = fields.attributes(from: 3).flag("member")
	}
}
