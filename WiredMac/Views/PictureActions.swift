import SwiftUI
import UniformTypeIdentifiers

/// What can be done with a picture that others have sent.
@MainActor
struct PictureActions {
	let session: Session
	let picture: RemotePicture

	var all: [TranscriptAction] {
		guard let shown = picture.shown else {
			guard picture.canBeLoaded else { return [] }

			return [TranscriptAction(title: String(localized: "Load Picture")) { [session, picture] in session.pictures.load(picture) }]
		}

		let export = PictureExport(file: shown.file, name: picture.picture.name)

		return [
			TranscriptAction(title: String(localized: "Open Picture")) { [session, picture] in session.pictures.open(picture) },
			TranscriptAction(title: String(localized: "Save Picture…"), perform: export.save),
			TranscriptAction(title: String(localized: "Copy Picture"), perform: export.copy),
		]
	}
}

/// A received picture as other applications get it. Its content decides what it is, and not the name that somebody has given it.
struct PictureExport: Transferable {
	let file: PictureFile
	private let name: String

	init(file: PictureFile, name: String) {
		self.file = file
		self.name = file.kind.fileName(name.printableLine)
	}

	static var transferRepresentation: some TransferRepresentation {
		representation(of: .png)
		representation(of: .jpeg)
		representation(of: .gif)
		representation(of: .heic)
		representation(of: .webp)
	}

	private static func representation(of kind: Picture.Kind) -> some TransferRepresentation<Self> {
		DataRepresentation(exportedContentType: kind.type) { $0.file.data }
			.suggestedFileName { $0.name }
			.exportingCondition { $0.file.kind == kind }
	}

	/// Saves it where the user wants.
	@MainActor
	func save() {
		let panel = NSSavePanel()

		panel.title = String(localized: "Save Picture")
		panel.nameFieldStringValue = name
		panel.allowedContentTypes = [file.kind.type]

		guard panel.runModal() == .OK, let url = panel.url else { return }

		do {
			try write(to: url)
		} catch {
			NSAlert(error: error).runModal()
		}
	}

	func write(to url: URL) throws {
		try file.data.write(to: url, options: .atomic)
		url.quarantine()
	}

	@MainActor
	func copy() {
		Task { await copy(to: .general) }
	}

	/// Not every application takes each format, so there is also a usual one.
	@MainActor
	func copy(to pasteboard: NSPasteboard) async {
		let file = file, count = pasteboard.clearContents()

		pasteboard.setData(file.data, forType: NSPasteboard.PasteboardType(file.kind.type.identifier))

		// The user can have copied something else meanwhile.
		if file.kind != .png, let png = try? await runInThread({ try file.image(maximumSide: PicturePreparation.usualSide).file(as: .png) }),
			pasteboard.changeCount == count {
			pasteboard.addTypes([.png], owner: nil)
			pasteboard.setData(png, forType: .png)
		}
	}
}
