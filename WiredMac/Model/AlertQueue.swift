import Foundation
import Observation

/// What the user has to be told or asked. Alerts wait for each other, so that none gets lost.
@MainActor @Observable
final class AlertQueue {
	struct Failure: Equatable {
		var title: String
		var message: String
		/// The number of transfers that it is about.
		var transferCount = 0
		/// The number of files that it is about, of which a part is not sent.
		var resourceForkCount = 0
	}

	/// Whether to accept the new certificate of a server. The connection is already closed.
	struct CertificateQuestion: Identifiable {
		let id = UUID()
		var change: CertificateChange
		/// Whether it is about a tracker, which gets no password.
		var isTracker = false
		var accept: @MainActor () -> Void
	}

	/// Whether to create an account on a server where the user already has one.
	struct AccountQuestion: Identifiable {
		let id = UUID()
		var login: String
		var serverName: String
		var address: ServerAddress
		var create: @MainActor () -> Void

		var message: String {
			[
				String(localized: "You have the account “\(login)” on “\(serverName)”. The invitation is only necessary for another one."),
				String(localized: "Address: \(address.fullName)"),
				address.isAmbiguous ? ServerAddress.ambiguityWarning : nil,
			].compactMap(\.self).joined(separator: "\n\n")
		}
	}

	enum Alert {
		case failure(Failure)
		case certificate(CertificateQuestion)
		case account(AccountQuestion)
	}

	/// Called with each failure, also when others are still shown.
	@ObservationIgnored var didFail: (Failure) -> Void = { _ in }

	private(set) var current: Alert?
	private var waiting: [Alert] = []

	var failure: Failure? {
		if case .failure(let failure) = current { failure } else { nil }
	}

	var certificateQuestion: CertificateQuestion? {
		if case .certificate(let question) = current { question } else { nil }
	}

	var accountQuestion: AccountQuestion? {
		if case .account(let question) = current { question } else { nil }
	}

	func show(_ alert: Alert) {
		if case .failure(let failure) = alert {
			didFail(failure)
		}

		if current == nil, waiting.isEmpty {
			current = alert
		} else {
			waiting.append(alert)
		}
	}

	/// Shows an error, with the name of the server that it is about.
	func show(_ error: any Error, of name: String? = nil) {
		let (title, reason) = error.titleAndReason

		show(.failure(Failure(title: name.map { String(localized: "\($0): \(title)") } ?? title, message: reason)))
	}

	/// Shows why a transfer has failed. Others that fail before the user has closed the alert share the next one.
	func showTransferFailure(_ error: any Error, of name: String) {
		let (title, reason) = error.titleAndReason
		var failure = Failure(title: String(localized: "\(name): \(title)"), message: reason, transferCount: 1)

		for (index, alert) in waiting.enumerated() {
			if case .failure(let other) = alert, other.transferCount > 0 {
				let count = other.transferCount + 1

				failure = Failure(title: String(localized: "\(count) Transfers Failed"),
					message: String(localized: "The list of transfers shows the reasons."), transferCount: count)
				waiting[index] = .failure(failure)

				return
			}
		}

		show(.failure(failure))
	}

	/// Warns about files that Wired can't send completely. Those that follow before the user has closed the alert share the next one.
	func showResourceForks(_ count: Int, name: String) {
		let index = waiting.firstIndex { if case .failure(let other) = $0 { other.resourceForkCount > 0 } else { false } }
		var count = count

		if let index, case .failure(let other) = waiting[index] {
			count += other.resourceForkCount
		}

		let message = count == 1 ? String(localized: "“\(name)” has a resource fork, which Wired Classic can't send. Only the data is sent, so the file may be damaged. Put it into an archive to send it completely.") :
			String(localized: "\(count) files have resource forks, which Wired Classic can't send. Only the data is sent, so the files may be damaged. Put them into an archive to send them completely.")
		let failure = Failure(title: String(localized: "Files Are Not Sent Completely"), message: message, resourceForkCount: count)

		if let index {
			waiting[index] = .failure(failure)
		} else {
			show(.failure(failure))
		}
	}

	/// Takes back a question that doesn't matter any more.
	func withdraw(_ id: CertificateQuestion.ID) {
		waiting.removeAll { if case .certificate(let question) = $0 { question.id == id } else { false } }

		if certificateQuestion?.id == id {
			dismiss()
		}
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

extension Error {
	fileprivate var titleAndReason: (title: String, reason: String) {
		let localized = self as? any LocalizedError

		return (localized?.errorDescription ?? localizedDescription, localized?.failureReason ?? "")
	}

	/// Why it has happened, or only what, if there is no reason.
	var reasonOrTitle: String {
		let (title, reason) = titleAndReason

		return reason.isEmpty ? title : reason
	}

	/// The error in one line.
	var fullDescription: String {
		let (title, reason) = titleAndReason

		return reason.isEmpty ? title : String(localized: "\(title): \(reason)")
	}
}
