import Foundation

/// What the user is asked before something happens.
enum Question: Equatable {
	case importInstallation(path: String)
	/// And whether the server begins to store the public chat with it, as it is from before 2.1.
	case restartAfterUpdate(storesChat: Bool)
	case restartAfterChange
	case quitWithoutSaving
	case changedByOthers(file: String)
	case replaceCertificate
	case deleteAccount(name: String)
	case reset(ServerReset.Kind, ServerReset.Contents)
}

/// The dialogs. They wait for the answer, because saving and quitting go on with it; tests answer them instead.
@MainActor
protocol Prompter: AnyObject {
	/// Whether the user chooses what the question offers, and not to keep things as they are.
	func confirms(_ question: Question) -> Bool
	func refuse(name: String)
	/// Tells that the server of the application with the old name belongs to this one now.
	func announceTakeover(from application: String)
	/// Tells that an old copy of the application can go, and shows it if the user wants to.
	func report(_ copy: OtherCopy)
	/// The new password for an account that must have one, or `nil`.
	func password(forAdministrator name: String) -> String?
	/// The one that the account gets with a reset, or `nil` if nothing shall happen.
	func newPassword(forAdministrator name: String) -> String?
	/// Tells where everything is that a reset has replaced.
	func announceReset(replaced urls: [URL])
	/// Tells that a reset was interrupted and is undone, and where files are that were written meanwhile.
	func announceRecovery(unused urls: [URL], isRunning: Bool)
	/// Whether to try again to put the files back, after whatever was in the way is gone.
	func triesAgain(after error: any Error) -> Bool
	func show(_ error: any Error)
}
