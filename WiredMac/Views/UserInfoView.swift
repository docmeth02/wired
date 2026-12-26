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

			HStack {
				Button("Message", systemImage: "envelope") { session.showConversation(with: person) }
					.buttonStyle(.borderedProminent)
					.disabled(!session.canWrite(to: person))
				Button("Private Chat") { session.startPrivateChat(with: person) }
					.disabled(session.isOwn(person))
			}

			ScrollView {
				if let info = session.inspectedInfo {
					details(info)
				} else if session.isLoadingUserInfo {
					LoadingView()
						.controlSize(.small)
						.frame(maxWidth: .infinity)
				}
			}
			.scrollBounceBehavior(.basedOnSize)

			Divider()

			HStack {
				IgnoreButton(settings: model.settings, person: person)
					.disabled(session.isOwn(person))

				if session.canKick(person) {
					Button("Kick…") { model.sheet = .kick(person, session) }
				}

				if session.canBan(person) {
					Button("Ban…") { model.sheet = .ban(person, session) }
				}
			}
		}
		.padding(18)
	}

	private var header: some View {
		HStack(alignment: .top, spacing: 12) {
			AvatarView(nick: person.nick, icon: person.icon, size: 44)

			VStack(alignment: .leading, spacing: 0) {
				Text(person.nick)
					.font(.system(size: 17, weight: .semibold))
					.accessibilityAddTraits(.isHeader)

				Group {
					if person.isIdle, let info = session.inspectedInfo, info.isIdle, let date = info.idleDate {
						Text("Idle for \(date.elapsedTime)")
					}

					if !person.status.isEmpty {
						Text(person.status)
					}
				}
				.font(.callout)
				.foregroundStyle(.secondary)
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
				DetailRow("Login", info.login)
				DetailRow("Address", info.host.isEmpty || info.host == info.address ? info.address : "\(info.address) (\(info.host))")

				if let date = info.loginDate {
					DetailRow("Online", String(localized: "\(date.elapsedTime), since \(date.relativeDescription(in: .middleOfSentence))"))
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
	}
}

private extension UserInfo {
	/// "Wired Client 1.4 on macOS 27.0 (arm64)" for "Wired Client/1.4 (macOS; 27.0; arm64) (…)".
	var clientDescription: String {
		guard let match = clientVersion.firstMatch(of: /^([^\/]+)\/(\S+) \(([^;)]+); ([^;)]+); ([^)]+)\)/) else { return clientVersion }

		return String(localized: "\(String(match.1)) \(String(match.2)) on \(String(match.3)) \(String(match.4)) (\(String(match.5)))")
	}
}
