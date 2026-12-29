import SwiftUI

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
