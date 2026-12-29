import AppKit
import ImageIO
import PDFKit
import SwiftUI

/// The windows with previews. Nothing in them loads anything from the network or runs scripts.
@MainActor
final class Previews: NSObject, NSWindowDelegate {
	private struct Preview {
		var window: NSWindow
		/// Is removed with the window.
		var folder: URL?
		var session: Session.ID
	}

	static let size = NSSize(width: 640, height: 700)

	private var previews: [Preview] = []

	/// Shows a file, whose folder is removed when the window closes.
	func show(_ url: URL, as kind: PreviewKind, of session: Session.ID) {
		show(PreviewView(url: url, kind: kind), title: url.lastPathComponent, size: Self.size, folder: url.deletingLastPathComponent(), session: session)
	}

	func show(_ picture: Picture, _ shown: ShownPicture, isPrivate: Bool, settings: Settings, of session: Session.ID) {
		let screen = NSScreen.main?.visibleFrame.size ?? Self.size

		show(PictureViewer(picture: picture, shown: shown, isPrivate: isPrivate, settings: settings), title: picture.name,
			size: PictureViewer.size(of: shown.file.shownDimensions, on: screen), folder: nil, session: session)
	}

	private func show(_ view: some View, title: String, size: NSSize, folder: URL?, session: Session.ID) {
		let window = PreviewWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable],
			backing: .buffered, defer: false)

		window.title = title
		window.isReleasedWhenClosed = false
		window.contentView = NSHostingView(rootView: view)
		window.setContentSize(size)
		window.delegate = self
		window.center()
		window.makeKeyAndOrderFront(nil)
		previews.append(Preview(window: window, folder: folder, session: session))
	}

	func close(of session: Session.ID) {
		previews.filter { $0.session == session }.forEach { $0.window.close() }
	}

	func closeAll() {
		previews.forEach { $0.window.close() }
	}

	func windowWillClose(_ notification: Notification) {
		for preview in previews where preview.window === notification.object as? NSWindow {
			preview.folder.map(Transfers.removePreview)
		}

		previews.removeAll { $0.window === notification.object as? NSWindow }
	}
}

/// Closes with the keys Space and Escape, like Quick Look.
final class PreviewWindow: NSWindow {
	override func sendEvent(_ event: NSEvent) {
		// The field for finding text needs these keys itself.
		let isTyping = (firstResponder as? NSText)?.isFieldEditor == true

		if event.type == .keyDown, !isTyping, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
			[" ", "\u{1B}"].contains(event.charactersIgnoringModifiers) {
			close()
		} else {
			super.sendEvent(event)
		}
	}
}

struct PreviewView: View {
	private enum Content {
		case text(NSAttributedString)
		case document(PDFDocument)
		case image(CGImage)
		case none
	}

	private nonisolated static let maximumImageSize = 4096

	let url: URL
	let kind: PreviewKind

	@State private var content: Content?

	var body: some View {
		Group {
			switch content {
			case .text(let text):
				// Colours of rich text are made for paper.
				TextPreview(text: text)
					.environment(\.colorScheme, .light)
			case .document(let document):
				DocumentPreview(document: document)
			case .image(let image):
				Image(decorative: image, scale: 1)
					.resizable()
					.scaledToFit()
					.frame(maxWidth: CGFloat(image.width), maxHeight: CGFloat(image.height))
					.accessibilityLabel(url.lastPathComponent)
			case .some(.none):
				Text("This file can't be shown.")
					.foregroundStyle(.secondary)
			case nil:
				LoadingView()
			}
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.task { content = await Self.load(url, as: kind) }
	}

	/// Not on the main actor, because a large file takes some time.
	private nonisolated static func load(_ url: URL, as kind: PreviewKind) async -> sending Content {
		if kind == .image {
			return image(at: url).map(Content.image) ?? .none
		}

		guard let data = try? Data(contentsOf: url) else { return .none }

		switch kind {
		case .text:
			let text = [String.Encoding.utf8, .windowsCP1252, .isoLatin1].lazy.compactMap { String(data: data, encoding: $0) }.first

			return text.map { .text(plainText($0)) } ?? .none

		case .dosText:
			let encoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue))

			return String(data: data, encoding: String.Encoding(rawValue: encoding)).map { .text(plainText($0)) } ?? .none

		case .richText:
			guard let text = try? NSMutableAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
				documentAttributes: nil) else { return .none }

			text.removeUnsafeLinks()

			return .text(text)

		case .document:
			return PDFDocument(data: data).map(Content.document) ?? .none

		case .image:
			return .none
		}
	}

	private nonisolated static func plainText(_ text: String) -> NSAttributedString {
		NSAttributedString(string: text.printableText, attributes: [
			.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.black,
		])
	}

	/// Decodes an image in a size that fits a screen, whatever size it claims to have.
	private nonisolated static func image(at url: URL) -> CGImage? {
		CGImageSourceCreateWithURL(url as CFURL, nil)?.image(maximumSide: maximumImageSize)
	}
}

private extension NSMutableAttributedString {
	func removeUnsafeLinks() {
		enumerateAttribute(.link, in: NSRange(location: 0, length: length)) { link, range, _ in
			let url = link as? URL ?? (link as? String).flatMap(URL.init)

			if link != nil, url?.isWebLink != true {
				removeAttribute(.link, range: range)
			}
		}
	}
}

private extension URL {
	var isWebLink: Bool {
		["http", "https"].contains(scheme?.lowercased())
	}
}

private struct TextPreview: NSViewRepresentable {
	let text: NSAttributedString

	func makeNSView(context: Context) -> NSScrollView {
		let scrollView = NSTextView.scrollableTextView()

		if let textView = scrollView.documentView as? NSTextView {
			textView.isEditable = false
			textView.setAccessibilityLabel(String(localized: "Preview"))
			textView.isAutomaticLinkDetectionEnabled = false
			textView.textContainerInset = NSSize(width: 12, height: 12)
			textView.usesFindBar = true
			textView.appearance = NSAppearance(named: .aqua)
			textView.backgroundColor = .white
			textView.textStorage?.setAttributedString(text)
		}

		return scrollView
	}

	func updateNSView(_ view: NSScrollView, context: Context) {}
}

private struct DocumentPreview: NSViewRepresentable {
	final class Coordinator: NSObject, PDFViewDelegate {
		func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
			if url.isWebLink {
				NSWorkspace.shared.open(url)
			}
		}

		func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) {
			// The action names a file on this computer.
		}
	}

	let document: PDFDocument

	func makeCoordinator() -> Coordinator {
		Coordinator()
	}

	func makeNSView(context: Context) -> PDFView {
		let view = PDFView()

		view.autoScales = true
		view.delegate = context.coordinator
		view.document = document

		return view
	}

	func updateNSView(_ view: PDFView, context: Context) {}
}
