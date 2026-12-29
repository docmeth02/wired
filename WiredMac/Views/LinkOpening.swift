import SwiftUI

/// Opens links, but first asks if their text doesn't say where they lead.
@MainActor @Observable
final class LinkOpener {
	struct Question {
		let address: LinkAddress
		let text: String

		var message: String {
			let isContradicted = address.isContradicted(by: text)
			let text = LinkAddress.shownText(text)
			let address = address.shownString

			return isContradicted ?
				String(localized: "“\(text)” looks like another address, but the link leads to:\n\n\(address)") :
				String(localized: "“\(text)” leads to:\n\n\(address)")
		}
	}

	var question: Question?

	/// Opens a link with this text.
	func open(_ address: LinkAddress, text: String, with openURL: OpenURLAction) {
		if address.isShown(by: text) {
			openURL(address.url)
		} else {
			question = Question(address: address, text: text)
		}
	}
}

extension LinkAddress {
	/// How much of an address is shown. The host always fits.
	private static let shownLength = 500
	/// Nobody reads more of the text of a link. This also keeps the search in it short.
	private static let maximumTextLength = 200

	/// Whether the text of a link is an address of the same server, so that it says where the link leads.
	func isShown(by text: String) -> Bool {
		// Other scripts have letters that look the same.
		guard text.utf8.allSatisfy({ $0 < 0x80 }), let shown = LinkAddress(typed: text), shown.host == host, shown.url.port == url.port else { return false }

		return text.contains("://") ? shown.url.scheme == url.scheme : url.scheme != "wired"
	}

	/// Whether a text could be taken for the address of another host.
	func isContradicted(by text: String) -> Bool {
		guard text.utf8.count <= Self.maximumTextLength * 4 else { return true }

		// Other full stops separate the parts of a name as well.
		let text = text.replacing(/[\u{3002}\u{FF0E}\u{FF61}]/, with: ".")
		let names = text.matches(of: /(?:[\p{L}\p{M}\p{N}\p{Pd}_]+\.)+(?:\p{L}{2,}|\p{N}+)|:\/\/[^\s\/]+|\[[0-9A-Fa-f.]*:[0-9A-Fa-f:.]*\]/).map(\.output)

		return names.contains { name in
			// Numbers such as 1.5 are no address, but four of them are.
			guard name.contains(where: \.isLetter) || name.split(separator: ".").count == 4 || name.contains(":") else { return false }

			return LinkAddress(typed: name.hasPrefix("://") ? "https\(name)" : String(name)).map { $0.host.withoutPrefix != host.withoutPrefix } ?? true
		}
	}

	var shownString: String {
		string.shortened(to: Self.shownLength)
	}

	static func shownText(_ text: String) -> String {
		text.shortened(to: maximumTextLength).printableLine
	}
}

private extension String {
	func shortened(to length: Int) -> String {
		let start = String(unicodeScalars.prefix(length))

		return start == self ? self : start + "…"
	}

	/// The same site usually has both names.
	var withoutPrefix: Substring {
		hasPrefix("www.") ? dropFirst(4) : self[...]
	}
}

/// Shows the question for the links in a view.
struct LinkOpening: ViewModifier {
	@State private var opener = LinkOpener()
	@Environment(\.openURL) private var openURL

	func body(content: Content) -> some View {
		content
			.environment(opener)
			.alert("Do you want to open this link?", isPresented: isPresented, presenting: opener.question) { question in
				let isContradicted = question.address.isContradicted(by: question.text)

				// The Return key must not open something that looks like another address.
				Button("Open Link", role: isContradicted ? .destructive : nil) { openURL(question.address.url) }
					.keyboardShortcut(isContradicted ? nil : .defaultAction)
				Button("Cancel", role: .cancel) {}
			} message: { question in
				Text(question.message)
			}
	}

	private var isPresented: Binding<Bool> {
		Binding(get: { opener.question != nil }, set: { newValue in
			if !newValue {
				opener.question = nil
			}
		})
	}
}
