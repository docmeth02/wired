/// What the user has chosen for pictures in chats, messages and boards.
struct PictureOptions: Codable, Equatable, Sendable {
	/// When pictures are loaded.
	enum Loading: String, Codable, CaseIterable, Sendable {
		case onClick
		/// Larger ones wait for a click.
		case small
		case always

		static let maximumBytes = 2_000_000
		/// A small file can have many pixels, which need memory.
		private static let maximumPixels = 50_000_000

		func includes(_ picture: Picture) -> Bool {
			guard picture.dimensions.width * picture.dimensions.height <= Self.maximumPixels else { return false }

			return switch self {
			case .onClick: false
			case .small: picture.size <= Self.maximumBytes
			case .always: true
			}
		}
	}

	/// How animated pictures move.
	enum Motion: String, Codable, CaseIterable, Sendable {
		case always, once, onHover, onClick

		/// Who has asked the system for less motion only sees it when they want.
		func with(reducedMotion: Bool) -> Motion {
			reducedMotion && self != .onHover ? .onClick : self
		}
	}

	var loading = Loading.small
	var motion = Motion.always
	/// Whether the pictures of the user are sent without the place, the time and the camera.
	var removesDetails = true
}
