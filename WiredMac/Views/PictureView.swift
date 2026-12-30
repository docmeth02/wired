import SwiftUI

/// A picture in a chat, a message or an entry. It has its final size from the beginning, so that nothing moves when it comes.
struct PictureView: View {
	nonisolated static let minimumSide = 44.0
	nonisolated private static let maximumSize = CGSize(width: 360, height: 280)

	let session: Session
	let picture: Picture
	/// The stored entry that it belongs to, if there is one.
	let entry: EntryID?
	/// Whether it has a menu of its own. In the chat, it is a part of that of the line.
	var hasMenu = true
	/// Called when it becomes known that the picture has to be turned, and so needs a place with other dimensions.
	var didTurn: () -> Void = {}

	@State private var playback = PicturePlayback()
	/// What this view has told that it shows.
	@State private var seen: RemotePicture?
	@Environment(\.accessibilityReduceMotion) private var reducesMotion

	private var remote: RemotePicture { session.pictures.picture(picture, of: entry) }

	var body: some View {
		let remote = remote

		Button { perform(with: remote) } label: {
			content(of: remote)
				.frame(maxWidth: .infinity, maxHeight: .infinity)
				.background(.quaternary.opacity(0.6))
				.clipShape(.rect(cornerRadius: 10))
				.overlay {
					RoundedRectangle(cornerRadius: 10)
						.strokeBorder(.separator)
				}
				.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.overlay(alignment: .bottomLeading) { playButton(for: remote) }
		.onHover { playback.isHovered = $0 }
		.help(help(for: remote))
		.contextMenu {
			if hasMenu {
				ForEach(PictureActions(session: session, picture: remote).all, id: \.title) { action in
					Button(action.title, action: action.perform)
				}
			}
		}
		.accessibilityLabel("Picture \(picture.name)")
		.accessibilityValue(remote.stateDescription)
		.accessibilityHint(hint(for: remote))
		.accessibilityAddTraits(.isImage)
		.onAppear { see(remote) }
		.onDisappear { see(nil) }
		.onChange(of: ObjectIdentifier(remote)) { see(remote) }
		.onChange(of: session.settings.pictureOptions.loading) { session.pictures.update() }
		.onChange(of: remote.dimensions, didTurn)
	}

	private func see(_ remote: RemotePicture?) {
		guard remote !== seen else { return }

		seen.map(session.pictures.disappear)
		seen = remote
		remote.map(session.pictures.appear)
	}

	/// The size on the screen, which fits into the width that is there.
	nonisolated static func size(of dimensions: PictureDimensions, width availableWidth: Double = .infinity) -> CGSize {
		guard dimensions.isAllowed else { return CGSize(width: min(220, availableWidth), height: 100) }

		let (width, height) = (Double(dimensions.width), Double(dimensions.height))
		let scale = min(maximumSize.width / width, maximumSize.height / height, availableWidth / width, 1)

		return CGSize(width: max((width * scale).rounded(), minimumSide), height: max((height * scale).rounded(), minimumSide))
	}

	// MARK: - Content

	@ViewBuilder
	private func content(of remote: RemotePicture) -> some View {
		switch remote.state {
		case .shown(let shown):
			Image(decorative: shown.image, scale: 1)
				.resizable()
				.scaledToFit()
				.overlay {
					if shown.isAnimated {
						AnimatedPicture(picture: shown, playback: $playback, motion: motion)
					}
				}
		case .loading:
			LoadingView()
				.controlSize(.small)
		case .waiting:
			note(symbol: "photo", title: Text(picture.name), detail: Text(picture.description))
		case .failed(let error):
			note(symbol: "photo.badge.exclamationmark", title: Text(error.localizedDescription), detail: error.isTemporary ? Text("Click to try again") : nil)
		}
	}

	/// As much as there is room for.
	private func note(symbol: String, title: Text, detail: Text?) -> some View {
		ViewThatFits(in: .vertical) {
			VStack(spacing: 4) {
				Image(systemName: symbol)
					.font(.title2)
				title
					.lineLimit(2)
				detail
			}
			.fixedSize(horizontal: false, vertical: true)

			Image(systemName: symbol)
				.font(.title2)
		}
		.font(.callout)
		.multilineTextAlignment(.center)
		.foregroundStyle(.secondary)
		.padding(8)
	}

	private func help(for remote: RemotePicture) -> String {
		switch remote.state {
		case .waiting: "\(picture.name)\n\(String(localized: "Click to load the picture"))"
		case .failed(let error): error.localizedDescription
		case .loading, .shown: picture.name
		}
	}

	private func hint(for remote: RemotePicture) -> String {
		switch remote.state {
		case .shown: String(localized: "Opens the picture in a window")
		case .waiting: String(localized: "Loads the picture")
		case .failed(let error) where error.isTemporary: String(localized: "Tries it again")
		case .loading, .failed: ""
		}
	}

	private func perform(with remote: RemotePicture) {
		if remote.shown == nil {
			session.pictures.load(remote)
		} else {
			session.pictures.open(remote)
		}
	}

	// MARK: - Animation

	private var motion: PictureOptions.Motion {
		session.settings.pictureOptions.motion.with(reducedMotion: reducesMotion)
	}

	private var isPlaying: Bool {
		playback.isPlaying(motion)
	}

	@ViewBuilder
	private func playButton(for remote: RemotePicture) -> some View {
		if remote.shown?.isAnimated == true, motion != .onHover {
			Button(isPlaying ? "Stop Animation" : "Play Animation", systemImage: isPlaying ? "pause.fill" : "play.fill") { playback.isStarted = !isPlaying }
				.labelStyle(.iconOnly)
				.buttonStyle(.plain)
				.font(.callout)
				.frame(width: 26, height: 26)
				.background(.regularMaterial, in: .circle)
				.help(isPlaying ? "Stop Animation" : "Play Animation")
				.padding(6)
				// Whatever moves by itself needs it only when the pointer is there.
				.opacity(isPlaying && !playback.isHovered ? 0 : 1)
		}
	}
}

/// Whether an animated picture moves now.
struct PicturePlayback {
	/// What the user has clicked, or `nil` as long as the setting decides.
	var isStarted: Bool?
	var isHovered = false
	/// Whether all frames were seen once.
	var hasEnded = false

	func isPlaying(_ motion: PictureOptions.Motion) -> Bool {
		if let isStarted { return isStarted }

		return switch motion {
		case .always: true
		case .once: !hasEnded
		case .onHover: isHovered
		case .onClick: false
		}
	}

	func repeats(_ motion: PictureOptions.Motion) -> Bool {
		motion != .once || isStarted == true
	}

	/// Stops until the user wants to see it again, with a click or by coming back with the pointer.
	mutating func stop(_ motion: PictureOptions.Motion) {
		if motion == .onHover {
			isHovered = false
		} else {
			isStarted = false
		}
	}
}

extension Picture {
	/// The size of the file and of the picture.
	var description: String {
		"\(size.formatted(.byteCount(style: .file))) · \(dimensions.width.formatted()) × \(dimensions.height.formatted())"
	}
}

extension RemotePicture {
	/// What VoiceOver says besides the name.
	var stateDescription: String {
		switch state {
		case .shown: picture.description
		case .waiting: String(localized: "Not loaded, \(picture.description)")
		case .loading: String(localized: "Loading…")
		case .failed(let error): error.localizedDescription
		}
	}
}

/// The pictures of a message or an entry.
struct PictureList: View {
	let session: Session
	let pictures: [Picture]
	let entry: EntryID?

	var body: some View {
		FlowLayout(spacing: 6) {
			ForEach(pictures) { picture in
				let size = PictureView.size(of: session.pictures.picture(picture, of: entry).dimensions)

				PictureView(session: session, picture: picture, entry: entry)
					.frame(width: size.width, height: size.height)
			}
		}
	}
}

/// Shows the frames of a picture above its still image, as long as somebody can see them.
struct AnimatedPicture: NSViewRepresentable {
	let picture: ShownPicture
	@Binding var playback: PicturePlayback
	let motion: PictureOptions.Motion
	var maximumSide = PictureDecoder.usualSide

	func makeNSView(context: Context) -> AnimatedPictureView {
		AnimatedPictureView(PictureFrames(picture.file, maximumSide: maximumSide), count: picture.file.frameCount)
	}

	func updateNSView(_ view: AnimatedPictureView, context: Context) {
		view.didEnd = { playback.hasEnded = true }
		view.didFallBehind = { playback.stop(motion) }
		view.repeats = playback.repeats(motion)
		view.isPlaying = playback.isPlaying(motion)
	}

	static func dismantleNSView(_ view: AnimatedPictureView, coordinator: ()) {
		view.isPlaying = false
	}
}

class AnimatedPictureView: NSView {
	/// How often a hidden view looks whether it can be seen again.
	private static let pause = Duration.milliseconds(300)
	/// More animations don't move at the same time.
	static let maximumMovingCount = 8
	/// Those that move now.
	private static let moving = NSHashTable<AnimatedPictureView>.weakObjects()
	/// So many frames in a row can need more time than they are shown. One of them can be slow because of something else.
	private static let maximumLateCount = 5

	var repeats = true
	var didEnd: () -> Void = {}
	/// Called when the picture stays still because its frames can't be decoded in time.
	var didFallBehind: () -> Void = {}

	var isPlaying = false {
		didSet {
			guard isPlaying != oldValue else { return }

			work?.cancel()
			Self.moving.remove(self)
			work = isPlaying ? play() : nil
		}
	}

	private let frames: PictureFrames
	private let count: Int
	/// The next frame.
	private(set) var index = 0
	private var work: Task<Void, Never>?

	init(_ frames: PictureFrames, count: Int) {
		self.frames = frames
		self.count = count
		super.init(frame: .zero)
		wantsLayer = true
		layer?.contentsGravity = .resizeAspect
		setAccessibilityElement(false)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not supported")
	}

	deinit {
		work?.cancel()
	}

	/// Whether any part is on a screen, and not behind another window.
	var isVisible: Bool {
		window?.occlusionState.contains(.visible) == true && !visibleRect.isEmpty
	}

	/// Clicks are for the picture itself.
	override func hitTest(_ point: NSPoint) -> NSView? {
		nil
	}

	private func play() -> Task<Void, Never> {
		Task { [weak self, frames, count] in
			var lateCount = 0

			while !Task.isCancelled {
				guard let index = self?.index, let canMove = self?.canMove() else { return }

				guard canMove else {
					try? await Task.sleep(for: Self.pause)
					continue
				}

				let start = ContinuousClock.now

				// The still image stays if the file is damaged.
				guard let frame = await frames.frame(index), !Task.isCancelled else {
					self?.stopMoving()

					return
				}

				lateCount = frame.decodingTime > frame.duration ? lateCount + 1 : 0

				guard lateCount < Self.maximumLateCount else {
					self?.show(nil, next: 0)
					self?.stopMoving()
					self?.didFallBehind()

					return
				}

				self?.show(frame.image, next: (index + 1) % count)
				try? await Task.sleep(until: start + frame.duration)

				if index + 1 == count, !Task.isCancelled, self?.repeats == false {
					self?.stopMoving()
					self?.didEnd()

					return
				}
			}
		}
	}

	private func stopMoving() {
		if !Task.isCancelled {
			Self.moving.remove(self)
		}
	}

	/// Takes one of the places for moving views as long as somebody can see this one.
	private func canMove() -> Bool {
		guard isVisible else {
			Self.moving.remove(self)

			return false
		}

		guard !Self.moving.contains(self) else { return true }

		// A frame can stay for a long time, and nobody else would get the place of a hidden view until then.
		Self.moving.allObjects.filter { !$0.isVisible }.forEach(Self.moving.remove)

		guard Self.moving.allObjects.count < Self.maximumMovingCount else { return false }

		Self.moving.add(self)

		return true
	}

	/// Without an image, the still one below can be seen.
	private func show(_ image: CGImage?, next: Int) {
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		layer?.contents = image
		CATransaction.commit()
		index = next
	}
}
