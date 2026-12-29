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
		String(replacing: scalarsWithoutControls(except: allowed), in: self)
	}

	/// For each scalar the one that takes its place, or `nil` if there is nothing to replace.
	fileprivate func scalarsWithoutControls(except allowed: Set<Unicode.Scalar>) -> [Unicode.Scalar?]? {
		func isReplaced(_ scalar: Unicode.Scalar) -> Bool {
			scalar.isDeceptive && !allowed.contains(scalar)
		}

		guard unicodeScalars.contains(where: isReplaced) else { return nil }

		let scalars = Array(unicodeScalars)
		var result: [Unicode.Scalar?] = []
		var index = 0

		while index < scalars.count {
			let flagLength = Self.lengthOfFlag(at: index, in: scalars)

			if flagLength > 0 {
				result += scalars[index..<index + flagLength].map(Optional.some)
				index += flagLength
			} else {
				result.append(isReplaced(scalars[index]) ? "\u{FFFD}" : scalars[index])
				index += 1
			}
		}

		return result
	}

	private init(replacing scalars: [Unicode.Scalar?]?, in string: String) {
		self = scalars.map { String(String.UnicodeScalarView($0.compactMap(\.self))) } ?? string
	}

	/// The flags of regions such as Scotland are a black flag, the code of the region in tag characters and an end tag.
	/// Tag characters are invisible anywhere else.
	private static func lengthOfFlag(at start: Int, in scalars: [Unicode.Scalar]) -> Int {
		guard scalars[start] == "\u{1F3F4}" else { return 0 }

		let code = scalars[(start + 1)...].prefix(7).prefix {
			(0xE0030...0xE0039).contains($0.value) || (0xE0061...0xE007A).contains($0.value)
		}

		guard (3...6).contains(code.count), code.endIndex < scalars.count, scalars[code.endIndex] == "\u{E007F}" else { return 0 }

		return code.count + 2
	}
}

extension String {
	/// The first characters of a longer text, in one line.
	func beginning(_ length: Int) -> String {
		prefix(length).split(whereSeparator: \.isNewline).joined(separator: " ")
	}

	/// Text with several lines as Wired 1.2 allows it: the only control characters are tabs, and a line feed between two lines.
	var plainText: String {
		replacingForbidden(except: ["\t", "\n"])
	}

	/// The same in a single line.
	var plainLine: String {
		replacingForbidden(except: [])
	}

	private func replacingForbidden(except allowed: Set<Unicode.Scalar>) -> String {
		String(replacing: scalarsWithoutForbidden(except: allowed), in: self)
	}

	/// For each scalar the one that takes its place, or nothing if it is left out.
	fileprivate func scalarsWithoutForbidden(except allowed: Set<Unicode.Scalar>) -> [Unicode.Scalar?] {
		let lineEnds: Set<Unicode.Scalar> = ["\r", "\u{2028}", "\u{2029}"]
		var last: Unicode.Scalar?

		return unicodeScalars.map { scalar in
			guard scalar != "\0" else { return nil }

			defer { last = scalar }

			// CR and LF are one line end.
			guard scalar != "\n" || last != "\r" else { return nil }

			let scalar = lineEnds.contains(scalar) ? "\n" : scalar

			return scalar.properties.generalCategory == .control && !allowed.contains(scalar) ? " " : scalar
		}
	}

	/// A single character can have any length, so counting characters is no limit.
	func prefix(bytes count: Int) -> String {
		guard let end = utf8.index(startIndex, offsetBy: count, limitedBy: endIndex) else { return self }

		// This leaves out a part of a scalar.
		return String(unicodeScalars[..<end])
	}
}

extension FormattedText {
	/// Text from a server, without characters that could fake something else. `style` counts the bytes of the text as it was received.
	init(received text: String, style: String?, isLine: Bool = false) {
		let styles = style.map { TextStyle.all(in: $0, for: text) } ?? []

		// Everything else is as for text without formatting.
		guard !styles.isEmpty else {
			self.init(isLine ? text.printableLine : text.printableText)
			return
		}

		self.init(text, styles: styles)

		if let scalars = text.scalarsWithoutControls(except: isLine ? [] : ["\t", "\n", "\r"]) {
			self = replacing(scalars)
		}

		// Then parts can overlap that didn't before.
		self = coveringWholeCharacters.valid
	}

	/// Text as Wired 1.2 allows it, see `String.plainText` and `String.plainLine`. What can't be sent is left out of the formatting.
	func plain(isLine: Bool = false) -> FormattedText {
		guard !styles.isEmpty else { return FormattedText(isLine ? string.plainLine : string.plainText) }

		return replacing(string.scalarsWithoutForbidden(except: isLine ? [] : ["\t", "\n"])).coveringWholeCharacters.valid
	}
}

private extension Unicode.Scalar {
	/// Control characters, and characters that are invisible or change the direction of the text.
	/// The joiners that emoji and some scripts need are not among them.
	var isDeceptive: Bool {
		switch value {
		case 0x00...0x1F, 0x7F...0x9F, 0x061C, 0x200E...0x200F, 0x2028...0x202E, 0x2060...0x206F, 0xFFF9...0xFFFB:
			true
		case 0x00AD, 0x115F...0x1160, 0x180E, 0x200B, 0x3164, 0xFEFF, 0xFFA0, 0xE0000...0xE007F:
			true
		default:
			false
		}
	}
}
