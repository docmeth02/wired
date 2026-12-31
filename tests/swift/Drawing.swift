import SwiftUI
import Vision
import XCTest

/// Draws as on a display with Retina, whatever this computer has. Text recognition overlooks small texts otherwise, or
/// takes their letters for those of another alphabet.
private final class SharpWindow: NSWindow {
	override var backingScaleFactor: CGFloat { 2 }
}

/// Views in windows that are not shown, drawn into images; for the tests of the applications.
@MainActor
extension XCTestCase {
	/// What VoiceOver tells an application, so that all elements are there.
	func showAllToAccessibility() {
		NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
	}

	/// Opens a window that is not on a screen, and closes it after the test.
	func openWindow(_ view: NSView, width: CGFloat, height: CGFloat, styleMask: NSWindow.StyleMask = .titled) -> NSWindow {
		let window = SharpWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height), styleMask: styleMask,
			backing: .buffered, defer: false)

		window.isReleasedWhenClosed = false
		// The animations of windows that are not on a screen never end, and each of them holds a thread.
		window.animationBehavior = .none
		window.contentView = view
		window.alphaValue = 0
		window.ignoresMouseEvents = true
		window.orderBack(nil)

		addTeardownBlock { @MainActor in
			window.close()
		}

		return window
	}

	/// Draws the view in a window of this size and saves the images in the folder, if there is one. Checks that the texts
	/// can be read in English, and that VoiceOver has something to say about each element, and returns what it says.
	/// Text on paper is light in both appearances.
	func drawImages(of view: some View, name: String, size: NSSize, into folder: URL?, isPaper: Bool = false, showing texts: [String] = [],
		line: UInt = #line) async throws -> Set<String> {
		var labels: Set<String> = []
		let isEnglish = Locale.current.language.languageCode == .english

		for appearance in isEnglish || folder != nil ? [NSAppearance.Name.aqua, .darkAqua] : [.aqua] {
			let hostingView = NSHostingView(rootView: view)

			hostingView.sceneBridgingOptions = .all

			let window = openWindow(hostingView, width: size.width, height: size.height,
				styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])

			// The chat has only one text view, which a window keeps as long as it has the view around it.
			defer {
				window.close()
				window.contentView = nil
			}
			window.appearance = NSAppearance(named: appearance)

			let (image, shownText) = try await finishedImage(of: XCTUnwrap(window.contentView?.superview), showing: isEnglish ? texts : [])
			// Beside a scroll bar, which some computers always show.
			let scale = image.pixelsWide / Int(image.size.width)
			let background = try XCTUnwrap(image.colorAt(x: image.pixelsWide - 20 * scale, y: image.pixelsHigh - 6 * scale)?.usingColorSpace(.sRGB))

			XCTAssertEqual(background.brightnessComponent > 0.5, isPaper || appearance == .aqua, "\(name) \(appearance.rawValue)")

			if let folder {
				let file = folder.appending(path: "\(name)-\(appearance == .aqua ? "light" : "dark").png")

				try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: file)
			}

			if let shownText {
				for text in texts where isEnglish {
					XCTAssertTrue(shownText.shows(text), "\(name): no \(text) in \(shownText)", line: line)
				}
			}

			if appearance == .aqua {
				labels = try await checkAccessibility(of: window, name: name, line: line)
			}
		}

		return labels
	}

	/// The image as soon as it has all texts and doesn't change any more, or as it is after some seconds.
	/// Without a text if this computer can't read any.
	private func finishedImage(of view: NSView, showing texts: [String]) async throws -> (image: NSBitmapImageRep, text: String?) {
		let deadline = ContinuousClock.now + .seconds(10)
		var last: Data?
		var sameCount = 0

		while true {
			try await Task.sleep(for: .milliseconds(50))

			let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))

			fillSelections(in: view)
			view.cacheDisplay(in: view.bounds, to: image)

			let data = image.tiffRepresentation
			let isLate = ContinuousClock.now > deadline

			sameCount = data == last ? sameCount + 1 : 0
			last = data

			// Something may always move, such as a transfer.
			guard sameCount >= 3 || isLate else { continue }

			let text: String

			do {
				text = texts.isEmpty ? "" : try image.readText()
			} catch where ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil {
				// macOS can't read text in the virtual machines of GitHub. Everywhere else that is an error.
				print("The texts are not checked, as they can't be read here: \(error)")
				return (image, nil)
			}

			if isLate || texts.allSatisfy(text.shows) {
				return (image, text)
			}
		}
	}

	/// The system leaves a selection with a blurred background black in an image, also in its own tables.
	private func fillSelections(in view: NSView) {
		if let effectView = view as? NSVisualEffectView, effectView.material == .selection, !effectView.isHidden {
			let box = NSBox(frame: effectView.frame)

			box.boxType = .custom
			box.borderWidth = 0
			box.cornerRadius = 8
			box.fillColor = .unemphasizedSelectedContentBackgroundColor
			effectView.superview?.addSubview(box, positioned: .below, relativeTo: effectView)
			effectView.isHidden = true
		} else {
			view.subviews.forEach(fillSelections)
		}
	}

	/// VoiceOver needs a name for everything that can be used, and for pictures.
	private func checkAccessibility(of window: NSWindow, name: String, line: UInt) async throws -> Set<String> {
		let roles: Set<NSAccessibility.Role> = [.button, .checkBox, .colorWell, .disclosureTriangle, .image, .incrementor, .menuButton, .outline,
			.popUpButton, .progressIndicator, .radioButton, .radioGroup, .slider, .table, .textArea, .textField]
		var count = 0
		var found: Set<String> = []

		func walk(_ element: NSObject, path parentPath: String) {
			let role = element.accessibilityText("accessibilityRole", .role).map(NSAccessibility.Role.init)
			let label = element.accessibilityName
			let path = "\(parentPath)/\(role?.rawValue ?? "?")\(label.map { " “\($0)”" } ?? "")"

			count += 1
			label.map { _ = found.insert($0) }

			// On macOS 27.3.1, the label that SwiftUI gives to a text is its value.
			if role == .staticText, label?.isEmpty ?? true {
				element.accessibilityText("accessibilityValue", .value).map { _ = found.insert($0) }
			}

			// The system describes the buttons of a window, search fields and the triangles of a list.
			// On macOS 14, the name of a text is that of the area around it.
			let isNamedAround = role == .textArea && parentPath.hasSuffix("”")

			if let role, roles.contains(role), !isNamedAround, role != .disclosureTriangle || !path.contains("AXOutline"), !["NSTheme", "SearchField"].contains(where: String(describing: type(of: element)).contains) {
				XCTAssertFalse(label?.isEmpty ?? true, "\(name): no label for \(path)", line: line)
			}

			// An element that combines others can end up without their texts.
			if role == .unknown, label?.isEmpty ?? true, element.accessibilityElements.isEmpty {
				XCTAssertFalse(element.accessibilityText("accessibilityValue", .value)?.isEmpty ?? true, "\(name): nothing to say about \(path)", line: line)
			}

			if role == .incrementor {
				XCTAssertNotNil(element.accessibilityText("accessibilityValueDescription", .valueDescription), "\(name): no value for \(path)", line: line)
			}

			// Their parts belong to the system.
			for child in role == .scrollBar || role == .incrementor ? [] : element.accessibilityElements {
				walk(child, path: path)
			}
		}

		// The labels of fields are only there after somebody has asked for them.
		_ = window.accessibilityElements
		count = 0
		try await Task.sleep(for: .milliseconds(50))
		walk(window, path: "")
		XCTAssertGreaterThan(count, 5, "\(name): no elements", line: line)

		return found
	}
}

private extension NSBitmapImageRep {
	/// The height of the parts of a tall image, and how much they overlap.
	private static let partHeight = 1200
	private static let partOverlap = 200

	/// The text that can be read in the image, in one line. A tall image is read as a whole and in parts, as macOS 14 finds
	/// some small texts only in one of them.
	func readText() throws -> String {
		let image = try XCTUnwrap(cgImage)
		var texts = [try Self.readText(in: image)]

		if image.height > Self.partHeight {
			texts += try stride(from: 0, to: image.height - Self.partOverlap, by: Self.partHeight - Self.partOverlap).map { start in
				try Self.readText(in: XCTUnwrap(image.cropping(to: CGRect(x: 0, y: start, width: image.width, height: Self.partHeight))))
			}
		}

		return texts.joined(separator: " ")
	}

	private static func readText(in image: CGImage) throws -> String {
		let request = VNRecognizeTextRequest()

		request.recognitionLanguages = ["en-US"]
		request.usesLanguageCorrection = false
		try VNImageRequestHandler(cgImage: image).perform([request])

		return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
	}
}

/// Elements of SwiftUI only have the methods for this, and rows of lists only the older attributes.
extension NSObject {
	private func accessibilityObject(_ name: String, _ attribute: NSAccessibility.Attribute) -> Any? {
		let selector = Selector((name))

		if responds(to: selector), let object = perform(selector)?.takeUnretainedValue() {
			return object
		}

		let names = perform(NSSelectorFromString("accessibilityAttributeNames"))?.takeUnretainedValue() as? [String]

		guard names?.contains(attribute.rawValue) == true else { return nil }

		return perform(NSSelectorFromString("accessibilityAttributeValue:"), with: attribute.rawValue)?.takeUnretainedValue()
	}

	func accessibilityText(_ name: String, _ attribute: NSAccessibility.Attribute) -> String? {
		let object = accessibilityObject(name, attribute)

		return object as? String ?? (object as? NSAttributedString)?.string
	}

	/// What VoiceOver calls the element.
	var accessibilityName: String? {
		accessibilityText("accessibilityLabel", .description) ?? accessibilityText("accessibilityTitle", .title)
	}

	/// All that VoiceOver can say about the element and those in it, which are also the texts that it shows.
	var accessibilityTexts: [String] {
		[accessibilityName, accessibilityText("accessibilityValue", .value)].compactMap { $0 } + accessibilityElements.flatMap(\.accessibilityTexts)
	}

	/// The elements in this one that VoiceOver sees.
	var accessibilityElements: [NSObject] {
		NSAccessibility.unignoredChildren(from: accessibilityObject("accessibilityChildren", .children) as? [Any] ?? []) as? [NSObject] ?? []
	}
}

private extension String {
	/// Whether a text is in what was read in an image, where spaces are often missing or doubled, and letters and digits that
	/// look alike are mixed up, as in invitation codes.
	func shows(_ text: String) -> Bool {
		readable.contains(text.readable)
	}

	private var readable: String {
		String(compactMap { character in
			switch character {
			case "O", "Q", "D": "0"
			case "I", "l", "|": "1"
			case "Z": "2"
			case "S": "5"
			case "G": "6"
			case "B": "8"
			default: character.isWhitespace ? nil : character
			}
		})
	}
}
