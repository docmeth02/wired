import Foundation
import Observation

/// What the user has to be told or asked. Alerts wait for each other, so that none gets lost.
@MainActor @Observable
final class AlertQueue {
	struct Failure: Equatable {
		var title: String
		var message: String
	}

	/// Whether to accept the new certificate of a server. The connection is already closed.
	struct CertificateQuestion {
		var change: CertificateChange
		var accept: @MainActor () -> Void
	}

	enum Alert {
		case failure(Failure)
		case certificate(CertificateQuestion)
	}

	private(set) var current: Alert?
	private var waiting: [Alert] = []

	var failure: Failure? {
		if case .failure(let failure) = current { failure } else { nil }
	}

	var certificateQuestion: CertificateQuestion? {
		if case .certificate(let question) = current { question } else { nil }
	}

	func show(_ alert: Alert) {
		if current == nil, waiting.isEmpty {
			current = alert
		} else {
			waiting.append(alert)
		}
	}

	/// Shows an error, with the name of the server that it is about.
	func show(_ error: any Error, of name: String? = nil) {
		let localized = error as? any LocalizedError
		let title = localized?.errorDescription ?? error.localizedDescription

		show(.failure(Failure(title: name.map { "\($0): \(title)" } ?? title, message: localized?.failureReason ?? "")))
	}

	/// The next alert only follows after this one has closed, because the views don't show a new alert in its place.
	func dismiss() {
		current = nil

		guard !waiting.isEmpty else { return }

		Task {
			if current == nil, !waiting.isEmpty {
				current = waiting.removeFirst()
			}
		}
	}
}
