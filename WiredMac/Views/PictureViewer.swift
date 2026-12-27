import SwiftUI

/// A picture in a window of its own.
struct PictureViewer: View {
	nonisolated private static let maximumSide = 4096

	let picture: Picture
	let shown: ShownPicture
	/// Whether the server deletes it soon.
	let isPrivate: Bool
	let settings: Settings

	@State private var image: CGImage?
	@Environment(\.accessibilityReduceMotion) private var reducesMotion
	@State private var playback = PicturePlayback()

	/// The size of the window, which fits on the screen.
	static func size(of dimensions: PictureDimensions, on screen: CGSize) -> CGSize {
		let (width, height) = (Double(dimensions.width), Double(dimensions.height))
		let scale = min(screen.width * 0.8 / width, screen.height * 0.8 / height, 1)

		return CGSize(width: max(width * scale, 480), height: max(height * scale, 240) + 50)
	}

	var body: some View {
		VStack(spacing: 0) {
			content
				.frame(maxWidth: .infinity, maxHeight: .infinity)
			Divider()
			bar
		}
		// Dots of the picture stay sharp, and the same image is not decoded twice.
		.task {
			let file = shown.file

			image = try? await runInThread { try file.image(maximumSide: Self.maximumSide) }
		}
	}

	private var content: some View {
		Image(decorative: image ?? shown.image, scale: 1)
			.resizable()
			.scaledToFit()
			.overlay {
				if shown.isAnimated {
					AnimatedPicture(picture: shown, isPlaying: isPlaying, repeats: playback.repeats(motion), maximumSide: Self.maximumSide) { playback.hasEnded = true }
				}
			}
			.frame(maxWidth: Double(shown.file.shownDimensions.width), maxHeight: Double(shown.file.shownDimensions.height))
			.onHover { playback.isHovered = $0 }
			.accessibilityLabel("Picture \(picture.name)")
			.accessibilityAddTraits(.isImage)
	}

	private var motion: PictureOptions.Motion {
		settings.pictureOptions.motion.with(reducedMotion: reducesMotion)
	}

	private var isPlaying: Bool {
		playback.isPlaying(motion)
	}

	private var bar: some View {
		let export = PictureExport(file: shown.file, name: picture.name)

		return HStack(spacing: 10) {
			VStack(alignment: .leading, spacing: 1) {
				Text("\(shown.file.data.count.formatted(.byteCount(style: .file))) · \(shown.file.shownDimensions.width.formatted()) × \(shown.file.shownDimensions.height.formatted())" as String)

				if isPrivate {
					Text("The server deletes this picture after 24 hours at the latest.")
				}
			}
			.font(.callout)
			.foregroundStyle(.secondary)
			.lineLimit(1)

			Spacer(minLength: 0)

			if shown.isAnimated {
				Button(isPlaying ? "Stop Animation" : "Play Animation", systemImage: isPlaying ? "pause.fill" : "play.fill") { playback.isStarted = !isPlaying }
					.labelStyle(.iconOnly)
					.help(isPlaying ? "Stop Animation" : "Play Animation")
			}

			ShareLink(item: export, preview: SharePreview(picture.name, image: Image(decorative: shown.image, scale: 1))) {
				Label("Share…", systemImage: "square.and.arrow.up")
			}
			Button("Copy", action: export.copy)
				.keyboardShortcut("c", modifiers: .command)
			Button("Save…", action: export.save)
				.keyboardShortcut("s", modifiers: .command)
		}
		.fixedSize(horizontal: false, vertical: true)
		.padding(.horizontal, 14)
		.frame(height: 49)
	}
}
