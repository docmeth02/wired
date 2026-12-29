/// A picture in an entry or a message, as the server describes it. The file is somebody else's and can be anything, so
/// `PictureDecoder` checks it again.
struct Picture: Hashable, Identifiable, Sendable {
	/// The formats that a server takes, by their names in the protocol.
	enum Kind: String, CaseIterable, Sendable {
		case png, jpeg, gif, heic, webp
	}

	/// More in a message are not shown.
	static let maximumCount = 16

	var id: EntryID
	/// `nil` for a format that this client doesn't know.
	var kind: Kind?
	/// The bytes of the file.
	var size: Int
	var name: String
	/// Where it is among the files, or an empty string. Everybody who can see the files can load such a picture.
	var path: String
	/// In pixels, before any rotation that the file asks for.
	var dimensions: PictureDimensions

	/// Reads the attribute of a message, where pictures are separated by GS and their parts by RS.
	static func all(in attributes: Attributes) -> [Picture] {
		var pictures: [Picture] = []

		for item in (attributes["pictures"] ?? "").split(separator: "\u{1D}", maxSplits: maximumCount).prefix(maximumCount) {
			if let picture = Picture(item), !pictures.contains(where: { $0.id == picture.id }) {
				pictures.append(picture)
			}
		}

		return pictures
	}

	/// One that this client has sent.
	init(id: EntryID, kind: Kind, size: Int, name: String, dimensions: PictureDimensions) {
		(self.id, self.kind, self.size, self.name, self.dimensions) = (id, kind, size, name, dimensions)
		path = ""
	}

	private init?(_ item: Substring) {
		let parts = item.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init)

		guard parts.count >= 7, let id = EntryID(parts[0]), id > 0, let size = UInt32(parts[2]) else { return nil }

		self.id = id
		kind = Kind(rawValue: parts[1])
		self.size = Int(size)
		name = parts[3].prefix(bytes: 1000).printableLine
		path = RemotePath.isValid(parts[4]) ? parts[4] : ""
		dimensions = PictureDimensions(width: Int(UInt32(parts[5]) ?? 0), height: Int(UInt32(parts[6]) ?? 0))
	}

	/// Whether everybody who can see the files can load it, also those who can't read the message.
	var isPublic: Bool { !path.isEmpty }
}
