import Foundation

/// Brings pictures to the server, which tells on the first connection whether it has got them.
@MainActor
final class PictureUploads {
	private static let answerTimeout = Duration.seconds(30)
	/// If not everything could be sent, the server may already have said why.
	private static let refusalTimeout = Duration.seconds(5)

	private unowned let session: Session
	/// Those whose end the server has not told yet.
	private var waiting: [EntryID: AsyncStream<ServerError?>.Continuation] = [:]

	init(session: Session) {
		self.session = session
	}

	/// Returns the picture as a message can use it. `begin` is called with what counts the bytes that were sent.
	func send(_ file: PictureFile, name: String, begin: (TransferProgress) -> Void) async throws -> Picture {
		let name = file.kind.fileName(name)
		let connection = session.transferConnection
		let (answers, answer) = AsyncStream<ServerError?>.makeStream()
		var ready: (id: EntryID, hash: String)?

		defer {
			if let ready {
				waiting[ready.id] = nil
			}
		}

		// The answer about the transfer can come before anybody waits for it.
		try await session.perform([.attach(name: name, size: file.data.count)]) { [self] message in
			if case .pictureReady(let id, let hash) = message, ready == nil {
				ready = (id, hash)
				waiting[id] = answer
			}
		}

		guard let ready else { throw PictureError.noAnswer }

		begin(connection.progress)

		var problem: (any Error)?

		do {
			try await connection.send(file.data, with: TransferTicket(offset: 0, hash: ready.hash))
		} catch {
			try Task.checkCancellation()
			problem = error
		}

		let timeout = Task {
			if (try? await Task.sleep(for: problem == nil ? Self.answerTimeout : Self.refusalTimeout)) != nil {
				answer.finish()
			}
		}

		defer { timeout.cancel() }

		for await error in answers {
			// A failure without a reason says less than what has happened here.
			if let error { throw error.code == .commandFailed ? problem ?? error : error }

			return Picture(id: ready.id, kind: file.kind, size: file.data.count, name: name, dimensions: file.dimensions)
		}

		try Task.checkCancellation()

		throw problem ?? PictureError.noAnswer
	}

	func receiveEnd(of picture: EntryID, error: ServerError?) {
		waiting[picture]?.yield(error)
	}

	func connectionEnded() {
		waiting.values.forEach { $0.finish() }
		waiting = [:]
	}
}
