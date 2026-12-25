import SwiftUI

/// Changes a password that is never shown.
struct PasswordField: View {
	@Binding var change: AccountEditor.PasswordChange
	/// Whether there is a password now.
	let isSet: Bool

	var body: some View {
		HStack(spacing: 4) {
			SecureField("Password", text: text, prompt: prompt)
				.accessibilityLabel("Password")

			if isSet {
				if change == .unchanged {
					Button("Remove Password", systemImage: "xmark.circle") { change = .removed }
						.help("Remove the password")
				} else {
					Button("Keep Password", systemImage: "arrow.uturn.backward") { change = .unchanged }
						.help("Keep the password as it was")
				}
			}
		}
		.labelStyle(.iconOnly)
		.buttonStyle(.borderless)
	}

	private var text: Binding<String> {
		Binding(get: {
			if case .new(let password) = change { password } else { "" }
		}, set: { password in
			if !password.isEmpty {
				change = .new(password)
			} else if case .new = change {
				change = .unchanged
			}
		})
	}

	private var prompt: Text {
		isSet && change == .unchanged ? Text("Unchanged") : Text("No password")
	}
}
