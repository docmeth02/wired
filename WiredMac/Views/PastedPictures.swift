import SwiftUI
import UniformTypeIdentifiers

extension NSPasteboard {
	private static var pictureFiles: [ReadingOptionKey: Any] { [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]] }
	/// The original format first, with its animation.
	private static let pictureTypes = [.gif, .png, .jpeg, .heic, .webP, .tiff].map { (type: UTType) in PasteboardType(type.identifier) }

	/// The same as whether there are `pictures`, without reading them.
	var hasPictures: Bool {
		canReadObject(forClasses: [NSURL.self], options: Self.pictureFiles) || string(forType: .string) == nil && availableType(from: Self.pictureTypes) != nil
	}

	/// Puts pictures there, which `pictures` finds again.
	func copy(_ pictures: [PictureFile]) {
		clearContents()
		writeObjects(pictures.map { picture in
			let item = NSPasteboardItem()

			item.setData(picture.data, forType: PasteboardType(picture.kind.type.identifier))

			return item
		})
	}

	/// The pictures on the pasteboard: files, or those that were copied in this or another application. Text comes first,
	/// as many applications also offer a picture of it.
	var pictures: [PictureDraft.Source] {
		let urls = readObjects(forClasses: [NSURL.self], options: Self.pictureFiles) as? [URL] ?? []

		guard urls.isEmpty else { return urls.map(PictureDraft.Source.file) }
		guard string(forType: .string) == nil else { return [] }

		return (pasteboardItems ?? []).compactMap { item in
			guard let type = item.availableType(from: Self.pictureTypes), let data = item.data(forType: type) else { return nil }

			let name = String(localized: "Picture")

			guard type.rawValue != UTType.gif.identifier else { return .data(data, name: name) }

			return PictureDraft.Source(copied: data, name: name, archive: item.data(forType: PasteboardType(UTType.webArchive.identifier)), html: item.string(forType: .html))
		}
	}
}
