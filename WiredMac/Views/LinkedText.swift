import SwiftUI

/// Opens the links in a text, for those who can't click them.
struct LinkActions: View {
	let text: FormattedText

	@Environment(\.openURL) private var openURL
	@Environment(LinkOpener.self) private var opener: LinkOpener?

	var body: some View {
		let links = text.links

		ForEach(links.indices, id: \.self) { index in
			let link = links[index]

			Button("Open \(link.text)") {
				if let address = link.address {
					opener?.open(address, text: link.text, with: openURL)
				} else {
					openURL(link.url)
				}
			}
		}
	}
}

/// Text from others with its formatting, in which web and Wired addresses can be clicked.
struct LinkedText: View {
	let text: FormattedText
	/// The colors in the text have to be readable on this one.
	var backgroundColor = NSColor.windowBackgroundColor

	private static let maximumHelpLines = 10

	@Environment(\.openURL) private var openURL
	@Environment(LinkOpener.self) private var opener: LinkOpener?

	var body: some View {
		Group {
			if text.hasBlocks {
				let sections = text.sections

				VStack(alignment: .leading, spacing: 3) {
					ForEach(sections.indices, id: \.self) { SectionView(section: sections[$0], backgroundColor: backgroundColor) }
				}
			} else {
				Text(text.attributedString(on: backgroundColor))
			}
		}
		.textSelection(.enabled)
		.help(hiddenAddresses)
		.environment(\.openURL, OpenURLAction { url in
			open(url)

			return .handled
		})
	}

	private func open(_ url: URL) {
		let links = text.links.filter { $0.address != nil && $0.url == url }

		// Only the address is known, so that the text that says the least about it counts.
		if let link = links.first(where: { $0.address?.isShown(by: $0.text) == false }) ?? links.first, let address = link.address {
			opener?.open(address, text: link.text, with: openURL)
		} else {
			openURL(url)
		}
	}

	private var hiddenAddresses: String {
		let addresses = text.links.compactMap { link in
			link.address.flatMap { $0.string == link.text ? nil : "\(LinkAddress.shownText(link.text)): \($0.shownString)" }
		}

		return addresses.prefix(Self.maximumHelpLines).joined(separator: "\n")
	}
}

/// Lines that belong to the same blocks.
private struct SectionView: View {
	let section: FormattedText.Section
	let backgroundColor: NSColor

	var body: some View {
		let look = section.look

		HStack(alignment: .firstTextBaseline, spacing: 0) {
			if let look, look.indent > 0, !look.isFixedWidth {
				Text(verbatim: look.mark ?? "")
					.foregroundStyle(.secondary)
					.padding(.leading, max(look.markIndent, 0))
					.frame(width: look.indent, alignment: .leading)
			}

			let text = Text(section.text.attributedString(on: backgroundColor))

			if look?.isFixedWidth == true {
				text
					.font(.system(size: 14, design: .monospaced))
					.padding(6)
					.background(.primary.opacity(0.07), in: .rect(cornerRadius: 5))
			} else {
				text
			}
		}
		.overlay(alignment: .leading) {
			if let barIndent = look?.barIndent {
				Rectangle()
					.fill(.tertiary)
					.frame(width: 3)
					.padding(.leading, barIndent)
			}
		}
	}
}

extension FormattedText {
	struct Section {
		var text: FormattedText
		var look: BlockLook?
	}

	/// Parts of whole lines that look different.
	var sections: [Section] {
		var groups: [(range: Range<Int>, line: Line)] = []

		for line in lines {
			if let last = groups.last, !line.isFirstOfItem, last.line.quote == line.quote, last.line.item == line.item, last.line.pre == line.pre {
				groups[groups.count - 1].range = last.range.lowerBound..<line.range.upperBound
			} else {
				groups.append((line.range, line))
			}
		}

		return groups.map { Section(text: self[$0.range], look: BlockLook($0.line)) }
	}

	/// A link with formatting, or an address in the text, which has no other one behind it.
	struct Link {
		var text: String
		var url: URL
		var address: LinkAddress?
		fileprivate var range: Range<String.Index>
	}

	/// All that can be opened, in the order of the text.
	var links: [Link] {
		let formatted = styles.compactMap { style -> Link? in
			guard case .link(let address) = style.kind else { return nil }

			let range = characters(style.range)

			return Link(text: String(string[range]), url: address.url, address: address, range: range)
		}
		let others = TextLink.all(in: string).filter { link in !formatted.contains { $0.range.overlaps(link.range) } }

		return (formatted + others.map { Link(text: String(string[$0.range]), url: $0.url, range: $0.range) })
			.sorted { $0.range.lowerBound < $1.range.lowerBound }
	}

	/// The text for a view in SwiftUI, without what is about lines.
	@MainActor
	fileprivate func attributedString(on backgroundColor: NSColor) -> AttributedString {
		var result = AttributedString(string)

		func range(_ characters: Range<String.Index>) -> Range<AttributedString.Index>? {
			Range(characters, in: result)
		}

		for (bytes, style) in formattedParts {
			guard let range = range(characters(bytes)) else { continue }

			let intents: [(Bool, InlinePresentationIntent)] = [
				(style.isBold, .stronglyEmphasized), (style.isItalic, .emphasized), (style.isStruck, .strikethrough), (style.isCode, .code),
			]
			let intent = InlinePresentationIntent(intents.filter(\.0).map(\.1))

			if !intent.isEmpty {
				result[range].inlinePresentationIntent = intent
			}

			// Links always look like links.
			if let color = style.color, style.link == nil {
				result[range].swiftUI.foregroundColor = Color(nsColor: color.shade(on: backgroundColor))
			}
		}

		for link in links {
			if let range = range(link.range) {
				result[range].link = link.url
				result[range].underlineStyle = .single
			}
		}

		return result
	}
}

extension View {
	/// The look of what users write to each other outside of a chat, which has settings for it.
	func chatText() -> some View {
		font(.system(size: 15))
			.lineSpacing(3)
	}
}
