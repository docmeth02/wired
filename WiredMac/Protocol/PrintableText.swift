extension String {
	/// Text from a server in a single line, without characters that could fake something else.
	var printableLine: String {
		replacingControls(except: [])
	}

	/// Like `printableLine`, for text that may have several lines.
	var printableText: String {
		replacingControls(except: ["\t", "\n", "\r"])
	}

	private func replacingControls(except allowed: Set<Unicode.Scalar>) -> String {
		func isReplaced(_ scalar: Unicode.Scalar) -> Bool {
			scalar.isDeceptive && !allowed.contains(scalar)
		}

		guard unicodeScalars.contains(where: isReplaced) else { return self }

		return String(String.UnicodeScalarView(unicodeScalars.map { isReplaced($0) ? "\u{FFFD}" : $0 }))
	}
}

private extension Unicode.Scalar {
	/// Control characters, and format characters that are invisible or change the direction of the text.
	/// The joiners that emoji and some scripts need are not among them.
	var isDeceptive: Bool {
		switch value {
		case 0x00...0x1F, 0x7F...0x9F, 0x061C, 0x200E...0x200F, 0x2028...0x202E, 0x2060...0x2064, 0x2066...0x206F:
			true
		default:
			false
		}
	}
}
