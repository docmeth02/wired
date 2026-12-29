import Foundation

extension PictureLink {
	/// Loads what is there, which can be anything. The host is the one that has sent it, after all redirections.
	func content(maximumBytes: Int, with configuration: URLSessionConfiguration) async throws -> (data: Data, host: String?) {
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

		return (Data(content), response.url?.encodedHost)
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
