import Foundation
import os
import WiredNetworking

/// How a connection is encrypted.
struct LinkSecurity: Equatable, Sendable {
	var protocolVersion: String
	var cipher: String
	var cipherBits: UInt
	var certificateType: String
	var certificateBits: UInt
	var certificateHost: String
	/// The SHA-256 fingerprint of the certificate.
	var fingerprint: String
}

/// A TLS connection. Its methods block, except for `close()`, which also ends what other threads wait for.
final class Socket: Sendable {
	private struct State {
		var socket: WISocket?
		var isClosed = false
	}

	private static let connectTimeout: TimeInterval = 30
	private static let writeTimeout: TimeInterval = 5
	private static let wired2Port = 4871

	// WISocket is not marked as Sendable, but libwired lets several threads use a socket at the same time.
	private let state = OSAllocatedUnfairLock(uncheckedState: State())

	deinit {
		// Releasing a WISocket closes it.
		withLibwired {
			state.withLockUnchecked { $0.socket = nil }
		}
	}

	/// Connects without sending anything but the handshake. The certificate still has to be checked.
	func connect(to address: ServerAddress) throws(LinkError) -> LinkSecurity {
		try withLibwired { () throws(LinkError) in
			let socket = try open(address)
			let tls = WISocketTLS.forClient()

			tls?.setSSLCiphers("HIGH")

			guard socket.connect(with: tls, timeout: Self.connectTimeout, error: nil) else {
				throw address.port == Self.wired2Port ? .wired2Server : .notConnected(Self.lastError())
			}

			guard let fingerprint = socket.certificateFingerprint(), !fingerprint.isEmpty else { throw .certificateMissing }

			return LinkSecurity(protocolVersion: (socket.cipherVersion() ?? "").printableLine,
				cipher: (socket.cipherName() ?? "").printableLine, cipherBits: socket.cipherBits(),
				certificateType: (socket.certificateName() ?? "").printableLine, certificateBits: socket.certificateBits(),
				certificateHost: (socket.certificateHostname() ?? "").printableLine, fingerprint: fingerprint)
		}
	}

	private func open(_ address: ServerAddress) throws(LinkError) -> WISocket {
		guard let resolved = WIAddress(string: address.host, error: nil) else { throw .notConnected(Self.lastError()) }

		resolved.setPort(UInt(address.port))

		guard let socket = WISocket(address: resolved, type: WISocketTCP) else { throw .notConnected(Self.lastError()) }

		guard use(socket) else { throw .notConnected("") }

		socket.setInteractive(true)

		guard socket.connect(withTimeout: Self.connectTimeout, error: nil) else {
			let reason = Self.lastError()
			let wasRefused = wi_error_domain() == WI_ERROR_DOMAIN_ERRNO && wi_error_code() == ECONNREFUSED

			throw wasRefused && isWired2Server(resolved) ? .wired2Server : .notConnected(reason)
		}

		return socket
	}

	/// Makes `close()` close this socket. Returns `false` if that has already been called.
	private func use(_ socket: WISocket) -> Bool {
		state.withLockUnchecked { state in
			state.socket = socket

			return !state.isClosed
		}
	}

	/// Whether something listens on the port of Wired 2.0, on a computer that has no Wired 1.x server.
	private func isWired2Server(_ address: WIAddress) -> Bool {
		address.setPort(UInt(Self.wired2Port))

		guard let socket = WISocket(address: address, type: WISocketTCP), use(socket) else { return false }

		return socket.connect(withTimeout: 5, error: nil)
	}

	/// Returns what has arrived, or `nil` at the end of the connection. Waits without a limit if the timeout is 0.
	func read(atMost maximumCount: Int = 16 * 1024, timeout: TimeInterval = 0) throws(LinkError) -> Data? {
		try withLibwired { () throws(LinkError) -> Data? in
			guard let socket = state.withLockUnchecked({ $0.socket }) else { return nil }

			let pool = wi_pool_init(wi_pool_alloc())
			defer { wi_release(UnsafeMutableRawPointer(pool)) }

			var data = Data(count: maximumCount)
			let count = data.withUnsafeMutableBytes { wi_socket_read_buffer(socket.socket(), timeout, $0.baseAddress, $0.count) }

			guard count >= 0 else { throw .lost(Self.lastError()) }

			return count == 0 ? nil : data.prefix(Int(count))
		}
	}

	/// Whether the server has said that it ends the connection. Not all servers do that.
	var isEndedByServer: Bool {
		withLibwired {
			state.withLockUnchecked { $0.socket }.map { wi_socket_is_ended_by_peer($0.socket()) != 0 } ?? false
		}
	}

	/// After an error the connection is closed, which `read()` reports.
	func write(_ string: String) {
		withLibwired {
			_ = state.withLockUnchecked { $0.socket }?
				.write(string, encoding: String.Encoding.utf8.rawValue, timeout: Self.writeTimeout, error: nil)
		}
	}

	func write(_ data: Data, timeout: TimeInterval) throws(LinkError) {
		try withLibwired { () throws(LinkError) in
			guard let socket = state.withLockUnchecked({ $0.socket }) else { throw .closedByServer }

			let pool = wi_pool_init(wi_pool_alloc())
			defer { wi_release(UnsafeMutableRawPointer(pool)) }

			let count = data.withUnsafeBytes { wi_socket_write_buffer(socket.socket(), timeout, $0.baseAddress, $0.count) }

			guard count == data.count else { throw count == 0 ? .closedByServer : .lost(Self.lastError()) }
		}
	}

	func close() {
		withLibwired {
			let socket = state.withLockUnchecked { state in
				state.isClosed = true

				return state.socket
			}

			socket?.close()
		}
	}

	/// The last error of libwired, whose own messages are only in English. They are added where nothing else says what is wrong.
	private static func lastError() -> String {
		let message = WIError(domain: WILibWiredErrorDomain).localizedDescription

		return switch (wi_error_domain(), Int32(wi_error_code())) {
		case (WI_ERROR_DOMAIN_ERRNO, ECONNREFUSED):
			String(localized: "The server refused the connection. Perhaps it is not running, or uses another port.")
		case (WI_ERROR_DOMAIN_ERRNO, ETIMEDOUT):
			String(localized: "The server did not answer in time.")
		case (WI_ERROR_DOMAIN_ERRNO, EHOSTUNREACH), (WI_ERROR_DOMAIN_ERRNO, ENETUNREACH), (WI_ERROR_DOMAIN_ERRNO, ENETDOWN),
			(WI_ERROR_DOMAIN_ERRNO, EHOSTDOWN):
			String(localized: "The server can't be reached from this network.")
		case (WI_ERROR_DOMAIN_ERRNO, ECONNRESET), (WI_ERROR_DOMAIN_ERRNO, EPIPE), (WI_ERROR_DOMAIN_ERRNO, ECONNABORTED):
			String(localized: "The server has unexpectedly disconnected.")
		case (WI_ERROR_DOMAIN_GAI, _):
			String(localized: "There is no server with this name, or the network is not available.")
		case (WI_ERROR_DOMAIN_OPENSSL, _), (WI_ERROR_DOMAIN_OPENSSL_SSL, _):
			String(localized: "The encryption of the connection failed (\(message)).")
		default:
			String(localized: "An unexpected error occurred (\(message)).")
		}
	}
}

/// libwired needs to know the threads that use it, also when they release its objects.
private func withLibwired<Result, Failure>(_ body: () throws(Failure) -> Result) throws(Failure) -> Result {
	let isKnown = wi_thread_current_thread() != nil

	if !isKnown {
		wi_thread_enter_thread()
	}

	defer {
		if !isKnown {
			wi_thread_exit_thread()
		}
	}

	return try autoreleasepool(invoking: body)
}
