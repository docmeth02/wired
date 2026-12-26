@testable import WiredMacKit

// The same tests with servers for Wired 1.2.

final class ExtendedSessionTests: SessionTests {
	override class var usesExtendedServers: Bool { true }
}

final class ExtendedFileTests: FileTests {
	override class var usesExtendedServers: Bool { true }
}

final class ExtendedAccountTests: AccountTests {
	override class var usesExtendedServers: Bool { true }
}

final class ExtendedTransferTests: TransferTests {
	override class var usesExtendedServers: Bool { true }
}
