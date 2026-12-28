import SwiftUI

/// Asks for the login and password of a new account.
struct RegistrationView: View {
	let model: AppModel
	@Bindable var registration: Registration

	@Environment(\.dismiss) private var dismiss

	var body: some View {
		SheetFrame("Create an Account") {
			Text(registration.mode == .approval ? "Somebody who runs “\(registration.serverName)” decides about your application. Until then, the login is reserved for you." :
				registration.guest == nil ? "You get an account on “\(registration.serverName)” and are logged in with it." :
				"You get an account on “\(registration.serverName)” and are logged in with it. The connection as a guest ends.")
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)

			// A server can have any name.
			Text("Address: \(registration.address.fullName)")
				.textSelection(.enabled)
				.fixedSize(horizontal: false, vertical: true)

			if registration.address.isAmbiguous {
				ProblemText(ServerAddress.ambiguityWarning)
			}

			if registration.mode == .open, !registration.code.isEmpty {
				Text("Everybody can create an account on this server now, also without the invitation code.")
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}

			Group {
				LabeledField("Login") {
					TextField("Login", text: $registration.login, prompt: Text(verbatim: ""))
						.accessibilityLabel("Login")
						.focusedOnOpening()
				}

				NewPasswordFields(password: $registration.password, repeated: $registration.repeatedPassword)

				if registration.mode == .approval {
					LabeledField("About You") {
						TextField("About You", text: $registration.text, prompt: Text("Who are you, and how do you know this server?"), axis: .vertical)
							.accessibilityLabel("About You")
							.lineLimit(3...8)
					}
				}

				if registration.needsCode || registration.mode == .approval {
					LabeledField("Invitation Code") {
						TextField("Invitation Code", text: $registration.code, prompt: registration.needsCode ? Text(verbatim: "") : Text("If you have one, you don't have to wait"))
							.accessibilityLabel("Invitation Code")
							.font(.body.monospaced())
					}
				}

				Toggle(registration.guest?.bookmark == nil || registration.needsApproval ? "Save as bookmark" : "Use the new login in the bookmark", isOn: $registration.savesBookmark)
			}
			.disabled(registration.isRunning)

			ProblemText(registration.mode == .off ? String(localized: "The server does not accept registrations.") : registration.problem?.description ?? registration.failure ?? registration.linkProblem)
		} buttons: {
			if registration.isRunning {
				ProgressView()
					.controlSize(.small)
					.accessibilityLabel("Connecting")
			}

			Button("Cancel", role: .cancel) {
				registration.cancel()
				dismiss()
			}
			.keyboardShortcut(.cancelAction)
			Button(registration.needsApproval ? "Apply" : "Create Account") { model.register(registration) }
				.keyboardShortcut(.defaultAction)
				.disabled(!registration.canRegister)
		}
		.interactiveDismissDisabled(registration.isRunning)
	}
}

/// Changes the password of the user on a server.
struct ChangePasswordView: View {
	let session: Session

	@State private var old = ""
	@State private var password = ""
	@State private var repeated = ""
	@State private var isRunning = false
	@State private var failure: String?
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		SheetFrame("Change Password") {
			Text("This changes the password of “\(session.login)” on “\(session.name)”, and in your bookmarks. Other connections with this login stay, and need the new password the next time.")
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)

			Group {
				LabeledField("Old Password") {
					SecureField("Old Password", text: $old, prompt: Text(verbatim: ""))
						.accessibilityLabel("Old Password")
						.focusedOnOpening()
				}

				NewPasswordFields(password: $password, repeated: $repeated)
			}
			.disabled(isRunning)

			ProblemText(visibleProblem ?? failure)
		} buttons: {
			if isRunning {
				LoadingView()
					.controlSize(.small)
			}

			Button("Cancel", role: .cancel) { dismiss() }
				.keyboardShortcut(.cancelAction)
				.disabled(isRunning)
			Button("Change Password", action: change)
				.keyboardShortcut(.defaultAction)
				.disabled(isRunning || !session.canChangePassword || old.isEmpty || problem != nil)
		}
		.interactiveDismissDisabled(isRunning)
	}

	private var problem: PasswordProblem? {
		PasswordProblem(of: password, repeated: repeated, login: session.login, old: old)
	}

	/// The problem as soon as the user has filled in what it is about.
	private var visibleProblem: String? {
		password.isEmpty || problem == .notRepeated && repeated.isEmpty ? nil : problem?.description
	}

	private func change() {
		isRunning = true
		failure = nil

		Task {
			do {
				try await session.changePassword(from: old, to: password)
				dismiss()
			} catch {
				failure = PasswordProblem.explain(error)
			}

			isRunning = false
		}
	}
}

/// A new password, which has to be typed twice because nobody can see it.
private struct NewPasswordFields: View {
	@Binding var password: String
	@Binding var repeated: String

	var body: some View {
		HStack(alignment: .top, spacing: 14) {
			LabeledField("New Password") {
				SecureField("New Password", text: $password, prompt: Text(verbatim: ""))
					.accessibilityLabel("New Password")
			}

			LabeledField("Repeat") {
				SecureField("Repeat the new password", text: $repeated, prompt: Text(verbatim: ""))
					.accessibilityLabel("Repeat the new password")
			}
		}
	}
}

/// Why something in a sheet doesn't work yet, if there is a reason.
struct ProblemText: View {
	private let text: String?

	init(_ text: String?) {
		self.text = text
	}

	var body: some View {
		if let text {
			Label(text, systemImage: "exclamationmark.triangle.fill")
				.symbolRenderingMode(.multicolor)
				.font(.callout)
				.fixedSize(horizontal: false, vertical: true)
		}
	}
}

/// What users can do about their own account and with the sysop, for menus. A server for Wired 1.1 has none of it.
struct OwnAccountActions: View {
	let model: AppModel
	/// See `ListedSession`.
	private(set) weak var session: Session?

	var body: some View {
		if session?.canRegister == true {
			Button("Create an Account…") { session.map { model.sheet = .registration(Registration(guest: $0)) } }
		}

		if session?.hasProfiles == true, session?.isMember == true, session?.isConnected == true {
			Button("My Profile…") { session.map { model.sheet = .profile($0, login: $0.login, nick: $0.ownPerson?.nick ?? $0.login) } }
		}

		if session?.canChangePassword == true {
			Button("Change Password…") { session.map { model.sheet = .password($0) } }
		}

		PageButton(model: model, session: session)
	}
}
