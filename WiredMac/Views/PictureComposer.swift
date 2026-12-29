import SwiftUI
import UniformTypeIdentifiers

/// Who gets the pictures of a message, for what the user has to know before.
enum PictureAudience: Equatable {
	/// Everybody, also those who can only see the files.
	case everybody
	/// Those who can read an entry that is stored.
	case readers
	/// Some users for a short time. `missing` are the nicks of those whose programs can't show pictures.
	case some(missing: [String])
}

/// A field for a message that can have pictures. Without the right to send them, it is only the field.
struct PictureComposer<Field: View>: View {
	let session: Session
	let draft: PictureDraft
	let audience: PictureAudience
	/// Whether the text can't have pictures now, for example because it is an old one.
	var isOff = false
	/// Whether nothing can be sent here any more, so that the pictures can only be taken somewhere else.
	var hasEnded = false
	@ViewBuilder let field: Field

	var body: some View {
		let isPossible = session.canSendPictures && !isOff && !hasEnded

		VStack(spacing: 0) {
			if !draft.isEmpty, !isOff || hasEnded {
				PictureStrip(session: session, draft: draft, audience: audience, hasEnded: hasEnded)
			}

			HStack(alignment: .bottom, spacing: 0) {
				if isPossible {
					PictureButton(session: session, draft: draft)
						.labelStyle(.iconOnly)
						.font(.title3)
						.padding(.leading, 14)
						.padding(.bottom, 15)
				}

				field
					.environment(\.pictureTarget, isPossible && !draft.isSending ? PictureTarget(session: session, draft: draft) : nil)
			}
		}
	}
}

/// Lets the user choose pictures.
struct PictureButton: View {
	let session: Session
	let draft: PictureDraft

	@State private var isChoosing = false

	var body: some View {
		Button("Add Pictures…", systemImage: "photo.badge.plus") { isChoosing = true }
			.buttonStyle(.plain)
			.foregroundStyle(.secondary)
			.help("Add Pictures…")
			.disabled(draft.isSending)
			.fileImporter(isPresented: $isChoosing, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
				if case .success(let urls) = result {
					PictureTarget(session: session, draft: draft).add(urls.map(PictureDraft.Source.file))
				}
			}
	}
}

/// The chosen pictures above the text, how they are sent, and how far that is.
struct PictureStrip: View {
	private static let side = 72.0

	let session: Session
	@Bindable var draft: PictureDraft
	let audience: PictureAudience
	/// The space beside it.
	var margin = 16.0
	var hasEnded = false

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			if !draft.items.isEmpty || draft.readingCount > 0 {
				ScrollView(.horizontal) {
					HStack(spacing: 8) {
						ForEach(draft.items, content: tile)

						ForEach(draft.sources) { source in
							LoadingView()
								.controlSize(.small)
								.frame(width: Self.side, height: Self.side)
								.background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
								.overlay(alignment: .topTrailing) { removeButton(source.name) { draft.remove(source.id) } }
						}
					}
				}
				.scrollIndicators(.never)
				.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
			}

			if let problem = draft.problem {
				HStack(alignment: .firstTextBaseline) {
					Label(problem, systemImage: "exclamationmark.triangle")
						.font(.callout)
						.fixedSize(horizontal: false, vertical: true)

					if draft.items.isEmpty {
						Spacer(minLength: 0)
						Button("OK", action: draft.removeAll)
							.controlSize(.small)
					}
				}
			}

			if draft.isSending {
				HStack(spacing: 10) {
					ProgressView(value: draft.progress)
						.accessibilityLabel("Sending the pictures")
					Button("Cancel", action: draft.cancel)
						.controlSize(.small)
						.help("Stop sending. The text and the pictures stay here.")
				}
			} else if hasEnded {
				CopyPicturesButton(drafts: [draft])
					.controlSize(.small)
			} else if !draft.items.isEmpty {
				if draft.hasChanges(maximumBytes: session.maximumPictureBytes) {
					Toggle("Keep the original size and format", isOn: $draft.keepsOriginals)
						.font(.callout)
				}

				ForEach(notes, id: \.self) { note in
					Text(note)
						.font(.callout)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
				}
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(.horizontal, margin)
		.padding(.top, 12)
	}

	/// A still image, which says if there is more to see, and where that comes from. A click shows it.
	private func tile(_ item: PictureDraft.Item) -> some View {
		Button { session.pictures.open(item) } label: {
			Image(decorative: item.content.image, scale: 1)
				.resizable()
				.scaledToFill()
				.frame(width: Self.side, height: Self.side)
				.overlay(alignment: .topLeading) {
					if item.content.isAnimated {
						animationMark(for: item)
					}
				}
				.overlay(alignment: .bottom) {
					if let host = item.animationHost {
						// The end of the name says whose it is.
						Text(verbatim: host)
							.font(.system(size: 9))
							.lineLimit(1)
							.truncationMode(.head)
							.minimumScaleFactor(0.85)
							.padding(.horizontal, 3)
							.frame(width: Self.side, height: 15)
							.foregroundStyle(.white)
							.background(.black.opacity(0.65))
					}
				}
				.clipShape(.rect(cornerRadius: 8))
				.overlay {
					RoundedRectangle(cornerRadius: 8)
						.strokeBorder(.separator)
				}
				.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.help([session.settings.pictureOptions.removesDetails ? String(localized: "“\(item.name)” is sent as “\(Picture.Kind.neutralName)”.") : item.name,
			item.animationDescription].compactMap(\.self).joined(separator: "\n"))
		.accessibilityLabel("Picture \(item.name)")
		.accessibilityValue(item.animationDescription ?? "")
		.accessibilityHint("Opens the picture in a window")
		.accessibilityAddTraits(.isImage)
		.overlay(alignment: .topTrailing) { removeButton(item.name) { draft.remove(item.id) } }
	}

	private func animationMark(for item: PictureDraft.Item) -> some View {
		Group {
			if item.original.kind == .gif {
				Text(verbatim: "GIF")
			} else {
				Image(systemName: "play.fill")
			}
		}
		.font(.system(size: 9, weight: .bold))
		.padding(.horizontal, 5)
		.frame(height: 15)
		.foregroundStyle(.white)
		.background(.black.opacity(0.65), in: .capsule)
		.padding(4)
	}

	@ViewBuilder
	private func removeButton(_ name: String, action: @escaping () -> Void) -> some View {
		if !draft.isSending {
			Button("Remove \(name)", systemImage: "xmark.circle.fill", action: action)
				.labelStyle(.iconOnly)
				.buttonStyle(.plain)
				.symbolRenderingMode(.palette)
				.foregroundStyle(.white, .black.opacity(0.6))
				.padding(4)
				.help("Remove")
		}
	}

	/// What is not obvious, and can't be undone later.
	private var notes: [String] {
		let audienceNote: String? = switch audience {
		case .everybody: String(localized: "Everybody can see the pictures, and may find them among the files of the server.")
		case .readers: nil
		case .some(let missing):
			[String(localized: "The server deletes the pictures after 24 hours at the latest."),
				missing.isEmpty ? nil : String(localized: "The programs of these people can't show pictures: \(missing.formatted(.list(type: .and)))")]
				.compactMap(\.self).joined(separator: " ")
		}

		let animationNote = draft.items.contains(where: \.lacksAnimation) ? String(localized: "Only the still picture is used, because no animation could be loaded.") : nil
		let hasDetails = !session.settings.pictureOptions.removesDetails

		return [animationNote, audienceNote, hasDetails ? String(localized: "The names of the pictures, and what they say about the place, the time and the camera, are sent as well.") : nil].compactMap(\.self)
	}
}

private extension PictureDraft.Item {
	/// `nil` if nothing in it moves.
	var animationDescription: String? {
		guard content.isAnimated else { return nil }

		return animationHost.map { String(localized: "Animation from \($0)") } ?? String(localized: "Animation")
	}
}

/// Copies pictures that were chosen for something that is gone, so that they can be sent somewhere else.
struct CopyPicturesButton: View {
	let drafts: [PictureDraft]

	var body: some View {
		let pictures = drafts.flatMap(\.originals)

		if !pictures.isEmpty {
			Button("Copy My Pictures") { NSPasteboard.general.copy(pictures) }
				.help("Copies the pictures that you have chosen there and not sent")
				.disabled(drafts.contains { $0.readingCount > 0 })
		}
	}
}

/// Where the pictures go that are pasted or dropped into a field.
struct PictureTarget: Equatable, Sendable {
	let draft: PictureDraft
	let maximumCount: Int
	let maximumBytes: Int

	@MainActor
	init(session: Session, draft: PictureDraft) {
		self.draft = draft
		(maximumCount, maximumBytes) = (session.maximumPictureCount, session.maximumPictureBytes)
	}

	@MainActor
	func add(_ sources: [PictureDraft.Source]) {
		draft.add(sources, maximumCount: maximumCount, maximumBytes: maximumBytes)
	}
}

extension EnvironmentValues {
	/// `nil` if a field can only have text.
	@Entry var pictureTarget: PictureTarget?
}

extension View {
	/// Lets the user drop pictures here for the next message.
	func takesPictures(_ session: Session, _ draft: PictureDraft, isOff: Bool = false) -> some View {
		modifier(PictureDrop(session: session, draft: draft, isOff: isOff))
	}
}

private struct PictureDrop: ViewModifier {
	let session: Session
	let draft: PictureDraft
	let isOff: Bool

	@State private var isTargeted = false

	func body(content: Content) -> some View {
		content
			.onDrop(of: session.canSendPictures && !isOff && !draft.isSending ? [.fileURL, .image] : [], isTargeted: $isTargeted) { providers in
				Task {
					var sources: [PictureDraft.Source] = []

					for provider in providers {
						if let source = await provider.pictureSource() {
							sources.append(source)
						}
					}

					PictureTarget(session: session, draft: draft).add(sources)
				}

				return true
			}
			.overlay {
				if isTargeted {
					RoundedRectangle(cornerRadius: 10)
						.strokeBorder(.tint, lineWidth: 3)
						.padding(3)
						.allowsHitTesting(false)
				}
			}
	}
}

@MainActor
extension NSItemProvider {
	/// A file, or a picture from another application.
	func pictureSource() async -> PictureDraft.Source? {
		let name = suggestedName ?? String(localized: "Picture")

		if hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
			return await withCheckedContinuation { continuation in
				_ = loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url.map(PictureDraft.Source.file)) }
			}
		}

		let types = registeredTypeIdentifiers.filter { UTType($0)?.conforms(to: .image) == true }

		guard let type = types.contains(UTType.gif.identifier) ? UTType.gif.identifier : types.first, let data = await data(for: type) else { return nil }

		guard type != UTType.gif.identifier else { return .data(data, name: name) }

		return PictureDraft.Source(copied: data, name: name, archive: await self.data(for: UTType.webArchive.identifier),
			html: await self.data(for: UTType.html.identifier).map { String(decoding: $0, as: UTF8.self) })
	}

	private func data(for type: String) async -> Data? {
		guard hasItemConformingToTypeIdentifier(type) else { return nil }

		return await withCheckedContinuation { continuation in
			_ = loadDataRepresentation(forTypeIdentifier: type) { data, _ in continuation.resume(returning: data) }
		}
	}
}

private extension PictureDraft.Source {
	/// A still picture from another application, with the page and the HTML that came with it.
	init(copied data: Data, name: String, archive: Data?, html: String?) {
		let originals = [archive.map(PictureDraft.Original.archive), html.flatMap(PictureLink.init).map(PictureDraft.Original.link)].compactMap(\.self)

		self = originals.isEmpty ? .data(data, name: name) : .still(data, name: name, originals: originals)
	}
}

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
