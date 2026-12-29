import Foundation

/// What the user is asked before something happens.
enum Question: Equatable {
	case importInstallation(path: String)
	case restartAfterUpdate
	case restartAfterChange
	case quitWithoutSaving
	case changedByOthers(file: String)
	case replaceCertificate
	case deleteAccount(name: String)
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
	func show(_ error: any Error)
}
