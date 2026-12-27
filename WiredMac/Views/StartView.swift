import SwiftUI

struct StartView: View {
	@Bindable var model: AppModel

	var body: some View {
		GeometryReader { geometry in
			ScrollView {
				VStack(alignment: .leading, spacing: 28) {
					Text("Connect to a Server")
						.font(.system(size: 26, weight: .bold))
						.accessibilityAddTraits(.isHeader)

					ConnectForm(model: model)

					if !model.availableBookmarks.isEmpty {
						bookmarks
					}
				}
				.frame(maxWidth: 512)
				.padding(24)
				.frame(maxWidth: .infinity, minHeight: geometry.size.height)
			}
			.scrollBounceBehavior(.basedOnSize)
		}
		.background(Color(nsColor: .textBackgroundColor))
		.navigationTitle("Wired Classic")
	}

	private var bookmarks: some View {
		VStack(alignment: .leading, spacing: 10) {
			Text("Bookmarks")
				.font(.headline)
				.accessibilityAddTraits(.isHeader)

			LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
				ForEach(model.availableBookmarks) { bookmark in
					BookmarkCard(bookmark: bookmark, detail: model.distinction(of: bookmark) ?? bookmark.address.displayName) { model.connect(to: bookmark) }
				}
			}
			.disabled(model.isConnecting)
		}
	}
}

private struct ConnectForm: View {
	@Bindable var model: AppModel

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			Group {
				field("Address") {
					TextField("Address", text: $model.form.address, prompt: Text(verbatim: "harbor.example.com"))
						.accessibilityLabel("Address")
						.focusedOnOpening()
				}

				HStack(spacing: 14) {
					field("Login") {
						TextField("Login", text: $model.form.login, prompt: Text(verbatim: Credentials.guest))
							.accessibilityLabel("Login")
					}

					field("Password") {
						SecureField("Password", text: $model.form.password, prompt: Text(verbatim: ""))
							.accessibilityLabel("Password")
					}
				}
			}
			.disabled(model.isConnecting)

			HStack {
				Toggle("Save as bookmark", isOn: $model.form.savesBookmark)
					.disabled(model.isConnecting)

				Spacer()

				if model.isConnecting {
					ProgressView()
						.controlSize(.small)
						.accessibilityLabel("Connecting")
					Button("Cancel", role: .cancel) { model.cancel() }
						.keyboardShortcut(.cancelAction)
				} else {
					Button("Connect") { model.connect() }
						.buttonStyle(.borderedProminent)
						.keyboardShortcut(.defaultAction)
						.disabled(model.form.address.isEmpty)
				}
			}
			.controlSize(.large)

			Button("Create an Account…", action: model.askForRegistration)
				.buttonStyle(.link)
				.help("Ask the server whether you can create an account on it")
				.disabled(model.isConnecting || model.form.address.isEmpty)
		}
	}

	private func field(_ label: LocalizedStringKey, @ViewBuilder input: () -> some View) -> some View {
		VStack(alignment: .leading, spacing: 4) {
			Text(label)
				.font(.callout)
				.foregroundStyle(.secondary)
				.accessibilityHidden(true)
			input()
				.textFieldStyle(.roundedBorder)
				.controlSize(.large)
		}
	}
}

private struct BookmarkCard: View {
	let bookmark: Bookmark
	let detail: String
	let connect: () -> Void

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			VStack(alignment: .leading, spacing: 0) {
				Text(bookmark.label)
					.font(.system(size: 14, weight: .semibold))
				Text(detail)
					.font(.callout)
					.foregroundStyle(.secondary)
			}
			.lineLimit(1)

			Button("Connect", action: connect)
				.accessibilityLabel("Connect to \(bookmark.label)")
		}
		.padding(14)
		.frame(maxWidth: .infinity, alignment: .leading)
		.overlay {
			RoundedRectangle(cornerRadius: 8)
				.strokeBorder(.separator)
		}
	}
}
