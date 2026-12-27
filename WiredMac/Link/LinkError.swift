import Foundation

enum LinkError: Error, Equatable {
	/// The connection could not be made, with the reason.
	case notConnected(String)
	case wired2Server
	/// The server follows another draft of Wired 1.2.
	case otherDraft
	case certificateMissing
	case certificatesNotAccessible
	case certificateChanged(CertificateChange)
	/// The server did not say whether it accepts the login.
	case loginNotAnswered
	/// The tracker did not send its servers in time.
	case trackerNotAnswered
	/// The server closed the connection.
	case closedByServer
	/// The connection broke, with the reason.
	case lost(String)
}

struct CertificateChange: Equatable, Sendable {
	var address: ServerAddress
	var knownFingerprint: String
	var newFingerprint: String
}

extension LinkError: LocalizedError {
	var errorDescription: String? {
		switch self {
		case .notConnected:
			String(localized: "Could Not Connect")
		case .wired2Server, .otherDraft:
			String(localized: "Incompatible Server")
		case .certificateMissing:
			String(localized: "No Certificate")
		case .certificatesNotAccessible:
			String(localized: "Certificate Not Checked")
		case .certificateChanged:
			String(localized: "Certificate Changed")
		case .loginNotAnswered:
			String(localized: "Login Failed")
		case .trackerNotAnswered:
			String(localized: "No Answer")
		case .closedByServer, .lost:
			String(localized: "Connection Lost")
		}
	}

	var failureReason: String? {
		switch self {
		case .notConnected(let reason), .lost(let reason):
			reason
		case .wired2Server:
			String(localized: "This server appears to use the newer Wired 2.0 protocol, which is incompatible with this client. Please use a Wired 2.0 client instead.")
		case .otherDraft:
			String(localized: "This server and this client use different drafts of the Wired 1.2 protocol. Please install the latest version of both.")
		case .certificateMissing:
			String(localized: "The connection was closed, because the server did not present a usable certificate.")
		case .certificatesNotAccessible:
			String(localized: "The connection was closed, because the remembered certificates could not be read or saved.")
		case .certificateChanged:
			String(localized: "The connection was closed, because the server has another certificate than before.")
		case .loginNotAnswered:
			String(localized: "The connection was closed, because the server did not answer the login.")
		case .trackerNotAnswered:
			String(localized: "The connection was closed, because the tracker did not send its servers.")
		case .closedByServer:
			String(localized: "The server has unexpectedly disconnected.")
		}
	}
}
