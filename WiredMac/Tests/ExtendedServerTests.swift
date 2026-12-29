@testable import WiredMacKit

// The same tests with servers for Wired 1.2.

final class ExtendedSessionTests: SessionTests {
	override class var serverVersion: TestServer.Version { .extended }
}

final class ExtendedFileTests: FileTests {
	override class var serverVersion: TestServer.Version { .extended }
}

final class ExtendedAccountTests: AccountTests {
	override class var serverVersion: TestServer.Version { .extended }
}

final class ExtendedTransferTests: TransferTests {
	override class var serverVersion: TestServer.Version { .extended }
}

// And with the script that other tests use for what the server doesn't know yet, so that both behave the same.

final class SimulatedSessionTests: SessionTests {
	override class var serverVersion: TestServer.Version { .simulated }
}

final class SimulatedTransferTests: TransferTests {
	override class var serverVersion: TestServer.Version { .simulated }
}
