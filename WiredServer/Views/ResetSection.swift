import SwiftUI

/// Goes back to a new server, wholly or in part.
struct ResetSection: View {
	let model: ServerModel

	var body: some View {
		Section {
			row("Restore Default Settings…", note: "For settings that are mixed up. The port and the folders stay as they are, and so does how long the server keeps chat, pictures and events.",
				.settings)
			row("Reset Accounts and Permissions…", note: "If nobody can log in as administrator any more, or if the privileges are mixed up. You choose a new password for “admin”.",
				.accounts)
			row("Reset Server…", note: "Also removes chat, boards, news, pictures and bans from the server. The port and the certificate stay as they are.", .server)
		} header: {
			Text("Reset")
		} footer: {
			SettingsNote("The shared files are never touched. Nothing is deleted: what is replaced goes to a folder in the data folder.")
		}
	}

	private func row(_ title: LocalizedStringKey, note: LocalizedStringKey, _ kind: ServerReset.Kind) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			// The dialogs would keep the button pressed.
			Button(title) { Task { model.reset(kind) } }
			SettingsNote(note)
		}
	}
}
