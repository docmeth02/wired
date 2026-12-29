import Foundation

/// The page that Safari puts on the pasteboard with a copied picture. It can come from strangers, so only the original of the
/// picture is taken out of it. Nothing of it is shown, run or loaded.
enum WebArchive {
	/// Many pages bring all their scripts.
	private static let maximumBytes = 100_000_000
	private static let maximumTextBytes = 100_000
	private static let binaryHeader = Data("bplist00".utf8)

	/// The animation that belongs to the only image of the page, and the host that it comes from. This takes some time.
	static func animation(in data: Data) -> (file: PictureFile, host: String?)? {
		// Safari only writes this format, and others could be nested without an end.
		guard data.count <= maximumBytes, data.starts(with: binaryHeader),
			let archive = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
			let page = archive["WebMainResource"] as? [String: Any], let text = page["WebResourceData"] as? Data, text.count <= maximumTextBytes,
			let source = imageSource(in: String(decoding: text, as: UTF8.self)),
			let address = address(source, relativeTo: (page["WebResourceURL"] as? String).flatMap(URL.init)) else { return nil }

		for case let resource as [String: Any] in archive["WebSubresources"] as? [Any] ?? [] {
			guard let content = resource["WebResourceData"] as? Data, Picture.Kind(content: content) == .gif,
				let other = resource["WebResourceURL"] as? String, self.address(other) == address else { continue }

			guard let file = try? PictureFile(content), file.frameCount > 1 else { return nil }

			return (file, URL(string: address)?.encodedHost)
		}

		return nil
	}

	/// Returns `nil` if there are several images, because the picture could be each of them.
	private static func imageSource(in html: String) -> String? {
		guard html.matches(of: /<img/.ignoresCase()).count == 1, let image = html.firstMatch(of: /<img[\s\/]((?:[^"'<>]|"[^"]*"|'[^']*')*)>/.ignoresCase()) else { return nil }

		return image.1.imageSource
	}

	/// The same text for all ways to write an address.
	private static func address(_ text: String, relativeTo page: URL? = nil) -> String? {
		guard let url = URL(string: text, relativeTo: page)?.absoluteURL.standardized, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
			let scheme = components.scheme?.lowercased() else { return nil }

		components.scheme = scheme
		components.encodedHost = components.encodedHost?.lowercased()
		components.fragment = nil

		if let port = components.port, ["http": 80, "https": 443][scheme] == port {
			components.port = nil
		}

		return components.string
	}
}

extension Substring {
	/// Where the image is, if these are the attributes of an `<img>` in HTML.
	var imageSource: String? {
		guard let source = matches(of: /([^\s"'>\/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?/).first(where: { $0.1.lowercased() == "src" }),
			let value = source.2 ?? source.3 ?? source.4 else { return nil }

		return CFXMLCreateStringByUnescapingEntities(nil, String(value) as CFString, nil) as String?
	}
}
