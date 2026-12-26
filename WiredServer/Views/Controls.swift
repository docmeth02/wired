import SwiftUI

/// A text setting in a form.
struct SettingsField: View {
	private let title: LocalizedStringKey
	@Binding private var text: String
	private let prompt: LocalizedStringKey?

	init(_ title: LocalizedStringKey, text: Binding<String>, prompt: LocalizedStringKey? = nil) {
		self.title = title
		_text = text
		self.prompt = prompt
	}

	var body: some View {
		TextField(title, text: $text, prompt: prompt.map { Text($0) } ?? Text(verbatim: ""))
			.accessibilityLabel(title)
	}
}

/// A path in a form, which is shortened in the middle while it is not edited. The whole one is its tooltip and what
/// VoiceOver reads.
struct PathField: View {
	private let title: LocalizedStringKey
	private let label: String
	@Binding private var path: String

	init(_ title: LocalizedStringKey, label: String, path: Binding<String>) {
		self.title = title
		self.label = label
		_path = path
	}

	var body: some View {
		LabeledContent(title) {
			PathTextField(label: label, path: $path)
		}
	}
}

/// The text fields of SwiftUI can only cut off the end.
private struct PathTextField: NSViewRepresentable {
	let label: String
	@Binding var path: String

	@MainActor
	final class Coordinator: NSObject, NSTextFieldDelegate {
		var path: Binding<String>?

		func controlTextDidChange(_ notification: Notification) {
			if let field = notification.object as? NSTextField {
				path?.wrappedValue = field.stringValue
				field.toolTip = field.stringValue
			}
		}
	}

	func makeCoordinator() -> Coordinator {
		Coordinator()
	}

	func makeNSView(context: Context) -> NSTextField {
		let field = NSTextField()

		field.isBordered = false
		field.drawsBackground = false
		field.alignment = .right
		field.usesSingleLineMode = true
		field.cell?.isScrollable = true
		field.cell?.lineBreakMode = .byTruncatingMiddle
		field.delegate = context.coordinator
		field.cell?.setAccessibilityLabel(label)
		field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		return field
	}

	func updateNSView(_ field: NSTextField, context: Context) {
		context.coordinator.path = $path
		field.isEnabled = context.environment.isEnabled

		if field.stringValue != path {
			field.stringValue = path
		}

		field.toolTip = path
	}

	func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTextField, context: Context) -> CGSize? {
		CGSize(width: proposal.width ?? field.intrinsicContentSize.width, height: field.intrinsicContentSize.height)
	}
}

/// Takes an image that is dropped or pasted on it, and removes it with the Delete key.
struct ImageWell: NSViewRepresentable {
	let image: NSImage?
	let change: (NSImage?) -> Void

	@MainActor
	final class Coordinator: NSObject {
		var change: (NSImage?) -> Void = { _ in }

		@objc func imageChanged(_ view: NSImageView) {
			change(view.image)
		}
	}

	func makeCoordinator() -> Coordinator {
		Coordinator()
	}

	func makeNSView(context: Context) -> NSImageView {
		let view = NSImageView()

		view.isEditable = true
		view.imageFrameStyle = .grayBezel
		view.imageScaling = .scaleProportionallyDown
		view.target = context.coordinator
		view.action = #selector(Coordinator.imageChanged)
		// VoiceOver sees the cell, not the view.
		view.cell?.setAccessibilityLabel(String(localized: "Banner"))
		view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		return view
	}

	func updateNSView(_ view: NSImageView, context: Context) {
		context.coordinator.change = change
		view.image = image
	}
}

/// A field for any category, with the usual ones in a menu.
struct CategoryBox: NSViewRepresentable {
	@Binding var text: String

	@MainActor
	final class Coordinator: NSObject, NSComboBoxDelegate {
		var text: Binding<String>

		init(text: Binding<String>) {
			self.text = text
		}

		func controlTextDidChange(_ notification: Notification) {
			(notification.object as? NSComboBox).map { text.wrappedValue = $0.stringValue }
		}

		func comboBoxSelectionDidChange(_ notification: Notification) {
			guard let box = notification.object as? NSComboBox, let value = box.objectValueOfSelectedItem as? String else { return }

			text.wrappedValue = value
		}
	}

	func makeCoordinator() -> Coordinator {
		Coordinator(text: $text)
	}

	func makeNSView(context: Context) -> NSComboBox {
		let box = NSComboBox()

		box.addItems(withObjectValues: ConfigModel.categories)
		box.numberOfVisibleItems = ConfigModel.categories.count
		box.delegate = context.coordinator
		box.setAccessibilityLabel(String(localized: "Category"))
		box.placeholderString = String(localized: "Category")

		return box
	}

	func updateNSView(_ box: NSComboBox, context: Context) {
		context.coordinator.text = $text

		if box.stringValue != text {
			box.stringValue = text
		}
	}
}

/// Lets the user choose a file or folder in a sheet of the window.
@MainActor
func choose(_ panel: NSSavePanel, then use: @escaping (URL) -> Void) {
	guard let window = NSApplication.shared.keyWindow else { return }

	panel.beginSheetModal(for: window) { response in
		if response == .OK, let url = panel.url {
			use(url)
		}
	}
}
