import Foundation
import UniformTypeIdentifiers

/// Where the original of a still picture on the pasteboard is. Browsers only copy one frame of an animation, with the HTML for it.
struct PictureLink: Equatable, Sendable {
	private static let maximumLength = 10_000

	let address: URL

	/// Returns `nil` if the HTML is anything else than one image, or if the image is not a GIF that can be loaded safely.
	init?(html: String) {
		// A browser may say first how the text is encoded.
		guard html.utf8.count <= Self.maximumLength,
			let image = html.wholeMatch(of: /\s*(?:<meta\s+charset=["']?utf-8["']?\s*\/?>\s*)?<img[\s\/]((?:[^"'<>]|"[^"]*"|'[^']*')*)>\s*/.ignoresCase()),
			let source = image.1.matches(of: /([^\s"'>\/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?/).first(where: { $0.1.lowercased() == "src" }),
			let value = source.2 ?? source.3 ?? source.4,
			let text = CFXMLCreateStringByUnescapingEntities(nil, String(value) as CFString, nil) as String?,
			let address = URL(string: text), address.isSafe, address.path().lowercased().hasSuffix(".gif") else { return nil }

		self.address = address
	}

	/// The web server gets to know the address of the user, but neither the program nor the languages, and nothing is kept.
	static var configuration: URLSessionConfiguration {
		let configuration = URLSessionConfiguration.ephemeral

		configuration.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0", "Accept-Language": "*", "Accept": UTType.gif.preferredMIMEType ?? "*/*"]
		configuration.httpCookieStorage = nil
		configuration.httpShouldSetCookies = false
		configuration.urlCredentialStorage = nil
		configuration.urlCache = nil
		configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
		// In seconds, without any new data and for everything.
		configuration.timeoutIntervalForRequest = 10
		configuration.timeoutIntervalForResource = 30

		return configuration
	}

	/// Loads what is there, which can be anything.
	func content(maximumBytes: Int, with configuration: URLSessionConfiguration) async throws -> Data {
		let session = URLSession(configuration: configuration)

		defer { session.invalidateAndCancel() }

		let (bytes, response) = try await session.bytes(from: address, delegate: Rules())

		guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PictureError.gone }
		guard response.expectedContentLength <= maximumBytes else { throw PictureError.tooLarge(maximumBytes) }

		var content: [UInt8] = []

		for try await byte in bytes {
			guard content.count < maximumBytes else { throw PictureError.tooLarge(maximumBytes) }

			content.append(byte)
		}

		return Data(content)
	}

	/// The connection stays encrypted, and nobody is told who the user is.
	private final class Rules: NSObject, URLSessionTaskDelegate {
		func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
			request.url?.isSafe == true ? request : nil
		}

		func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
			(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
		}
	}
}

private extension URL {
	/// Whether it is encrypted, has no name or password, and does not lead into the network of the user. A name can still
	/// belong to an address there, which only gets the request if it has a valid certificate for that name.
	var isSafe: Bool {
		guard scheme?.lowercased() == "https", user() == nil, password() == nil, let host = host(percentEncoded: false), !host.isEmpty else { return false }

		return !ServerAddress(host: host).isLocal
	}
}
