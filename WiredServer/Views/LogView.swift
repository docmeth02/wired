import SwiftUI

/// The log of the server, which follows its end.
struct LogView: View {
	let log: LogModel

	var body: some View {
		LogText(log: log, revision: log.revision)
	}
}

private struct LogText: NSViewRepresentable {
	let log: LogModel
	let revision: Int

	func makeNSView(context: Context) -> NSScrollView {
		let scrollView = NSTextView.scrollableTextView()

		if let textView = scrollView.documentView as? NSTextView {
			textView.layoutManager?.replaceTextStorage(log.text)
			textView.isEditable = false
			textView.textContainerInset = NSSize(width: 8, height: 8)
			textView.setAccessibilityLabel(String(localized: "Log"))
		}

		return scrollView
	}

	func updateNSView(_ scrollView: NSScrollView, context: Context) {
		(scrollView.documentView as? NSTextView)?.scrollToEndOfDocument(nil)
	}

	/// The text outlives the view.
	static func dismantleNSView(_ scrollView: NSScrollView, coordinator: ()) {
		if let textView = scrollView.documentView as? NSTextView, let layoutManager = textView.layoutManager {
			layoutManager.textStorage?.removeLayoutManager(layoutManager)
		}
	}
}
