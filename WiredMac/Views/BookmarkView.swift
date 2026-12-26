import SwiftUI

/// A server that the user can connect to. If it has refused the password, another one can be entered here.
struct BookmarkView: View {
	let model: AppModel
	let bookmark: Bookmark

	@State private var password = ""
	@Environment(\.openSettings) private var openSettings

	private var refusal: String? { model.refusal(of: bookmark) }

	var body: some View {
		VStack(alignment: .leading, spacing: 20) {
			Text(bookmark.label)
				.font(.system(size: 26, weight: .bold))
				.accessibilityAddTraits(.isHeader)

			DetailGrid {
				DetailRow("Address", bookmark.address.displayName)
				DetailRow("Login", bookmark.loginOrGuest)
			}

			if let refusal {
				VStack(alignment: .leading, spacing: 10) {
					Label(refusal, systemImage: "exclamationmark.triangle.fill")
						.symbolRenderingMode(.multicolor)
						.fixedSize(horizontal: false, vertical: true)

					SecureField("Password", text: $password, prompt: Text("Password"))
						.textFieldStyle(.roundedBorder)
						.accessibilityLabel("Password")
						.frame(maxWidth: 260)
						.focusedOnOpening()
				}
				.disabled(model.isConnecting)
			}

			HStack {
				if model.connectingBookmark == bookmark.id {
					ProgressView()
						.controlSize(.small)
						.accessibilityLabel("Connecting")
					Button("Cancel", role: .cancel) { model.cancel() }
						.keyboardShortcut(.cancelAction)
				} else {
					Button("Connect") { model.connect(to: bookmark, password: password.isEmpty ? nil : password) }
						.buttonStyle(.borderedProminent)
						.keyboardShortcut(.defaultAction)
						.disabled(model.isConnecting)
				}

				Button("Edit…") {
					model.settingsPage = .bookmarks
					model.settingsBookmark = bookmark.id
					openSettings()
				}
			}
			.controlSize(.large)
		}
		.frame(maxWidth: 512, alignment: .leading)
		.padding(24)
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.background(Color(nsColor: .textBackgroundColor))
		.navigationTitle(bookmark.label)
		.onChange(of: refusal) { password = "" }
	}
}
