import SwiftUI

/// The details of a user, in place of the list of users.
struct UserInfoView: View {
	let model: AppModel
	let session: Session
	let person: Person

	var body: some View {
		// The time since the login goes on.
		TimelineView(.everyMinute) { _ in
			content
		}
	}

	private var content: some View {
		VStack(alignment: .leading, spacing: 14) {
			header

			ViewThatFits(in: .horizontal) {
				HStack { contactButtons }
				VStack(alignment: .leading) { contactButtons }
			}

			ScrollView {
				if let info = session.inspectedInfo {
					details(info)
				} else if session.isLoadingUserInfo {
					LoadingView()
						.controlSize(.small)
						.frame(maxWidth: .infinity)
				} else {
					VStack(alignment: .leading, spacing: 10) {
						Text("The details of the user could not be loaded.")
							.foregroundStyle(.secondary)
							.fixedSize(horizontal: false, vertical: true)
						Button("Try Again", action: session.loadUserInfo)
							.disabled(!session.canInspect)
					}
					.frame(maxWidth: .infinity, alignment: .leading)
				}
			}
			.scrollBounceBehavior(.basedOnSize)

			Divider()

			ViewThatFits(in: .horizontal) {
				HStack {
					ignoreButton
					RemoveButtons(model: model, session: session, person: person)
				}

				HStack {
					ignoreButton

					Menu("More") {
						RemoveButtons(model: model, session: session, person: person)
					}
					.fixedSize()
				}
			}
		}
		.padding(18)
	}

	@ViewBuilder
	private var contactButtons: some View {
		Button("Message", systemImage: "envelope") { session.showConversation(with: person) }
			.buttonStyle(.borderedProminent)
			.disabled(!session.canWrite(to: person))
		Button("Private Chat") { session.startPrivateChat(with: person) }
			.disabled(session.isOwn(person))
		ProfileButton(model: model, session: session, nick: person.nick, login: person.login, isMember: person.isMember)
	}

	private var ignoreButton: some View {
		IgnoreButton(settings: model.settings, person: person)
			.disabled(session.isOwn(person))
	}

	private var header: some View {
		HStack(alignment: .top, spacing: 12) {
			AvatarView(nick: person.nick, icon: person.icon, size: 44)

			VStack(alignment: .leading, spacing: 0) {
				Text(person.nick)
					.font(.system(size: 17, weight: .semibold))
					.lineLimit(2)
					.accessibilityAddTraits(.isHeader)

				if !person.status.isEmpty {
					Text(person.status)
						.font(.callout)
						.foregroundStyle(.secondary)
						.lineLimit(3)
						.help(person.status)
				}
			}

			Spacer(minLength: 0)

			HStack(spacing: 8) {
				Button("Reload", systemImage: "arrow.clockwise", action: session.loadUserInfo)
					.help("Reload")
					.disabled(session.isLoadingUserInfo || !session.canInspect)
				Button("Close", systemImage: "xmark") { session.inspect(nil) }
					.keyboardShortcut(.cancelAction)
					.help("Close")
			}
			.labelStyle(.iconOnly)
			.buttonStyle(.borderless)
		}
	}

	private func details(_ info: UserInfo) -> some View {
		VStack(alignment: .leading, spacing: 14) {
			DetailGrid {
				if let kind = person.kindDescription {
					DetailRow("Account", kind)
				}

				DetailRow("Login", info.login)

				if let address = info.addressDescription {
					DetailRow("Address", address)
				}

				if let date = info.loginDate {
					DetailRow("Online", String(localized: "\(date.elapsedTime), since \(date.relativeDescription(in: .middleOfSentence))"))
				}

				if person.isIdle, info.isIdle, let date = info.idleDate {
					DetailRow("person.idle", date.elapsedTime)
				}

				DetailRow("Version", info.clientDescription)
				DetailRow("Cipher", info.cipherBits.map { String(localized: "\(info.cipher), \(String($0)) bits") } ?? info.cipher)
			}

			transfers("Downloads", info.downloads)
			transfers("Uploads", info.uploads)
		}
	}

	@ViewBuilder
	private func transfers(_ title: LocalizedStringKey, _ transfers: [UserInfo.Transfer]) -> some View {
		if !transfers.isEmpty {
			VStack(alignment: .leading, spacing: 8) {
				Text(title)
					.font(.headline)
					.accessibilityAddTraits(.isHeader)

				ForEach(transfers.indices, id: \.self) { index in
					TransferDetails(transfer: transfers[index])
				}
			}
		}
	}
}

private struct TransferDetails: View {
	let transfer: UserInfo.Transfer

	var body: some View {
		VStack(alignment: .leading, spacing: 2) {
			Text(transfer.path.split(separator: "/").last.map(String.init) ?? transfer.path)
				.lineLimit(1)
				.truncationMode(.middle)
				.help(transfer.path)
			ProgressView(value: min(Double(transfer.transferred), Double(transfer.size)), total: max(Double(transfer.size), 1))
				.accessibilityHidden(true)
			Text("\(transfer.transferred.byteDescription) of \(transfer.size.byteDescription), \(transfer.speed.byteDescription)/s")
				.font(.caption)
				.foregroundStyle(.secondary)
		}
		.accessibilityElement(children: .combine)
	}
}

/// Names and values in two columns.
struct DetailGrid<Content: View>: View {
	@ViewBuilder let content: Content

	var body: some View {
		Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
			content
		}
		.font(.callout)
		.frame(maxWidth: .infinity, alignment: .leading)
	}
}

struct DetailRow: View {
	private let title: LocalizedStringKey
	private let value: String

	init(_ title: LocalizedStringKey, _ value: String) {
		self.title = title
		self.value = value
	}

	var body: some View {
		GridRow {
			Text(title)
				.foregroundStyle(.secondary)
			Text(value)
				.textSelection(.enabled)
				.fixedSize(horizontal: false, vertical: true)
				.frame(maxWidth: .infinity, alignment: .leading)
		}
		.accessibilityElement(children: .combine)
		// On macOS 14, text that can be selected would leave the element without any.
		.accessibilityLabel(Text(title) + Text(verbatim: ", \(value)"))
	}
}

extension UserInfo {
	/// The address and the name of the computer, as far as the server tells them.
	var addressDescription: String? {
		switch (address.isEmpty, host.isEmpty || host == address) {
		case (true, true): nil
		case (true, false): host
		case (false, true): address
		case (false, false): "\(address) (\(host))"
		}
	}
}

private extension UserInfo {
	/// "Wired Client 1.4 on macOS 27.0 (arm64)" for "Wired Client/1.4 (macOS; 27.0; arm64) (…)".
	var clientDescription: String {
		guard let match = clientVersion.firstMatch(of: /^([^\/]+)\/(\S+) \(([^;)]+); ([^;)]+); ([^)]+)\)/) else { return clientVersion }

		return String(localized: "\(String(match.1)) \(String(match.2)) on \(String(match.3)) \(String(match.4)) (\(String(match.5)))")
	}
}
