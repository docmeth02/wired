import SwiftUI

/// What an account may do beyond the privileges: what is set, and what follows from the privileges or the group.
struct RightsView: View {
	private static let groups: [(title: LocalizedStringKey, rights: [Right])] = [
		("Chat", [.readHistory, .readLatest, .styleText, .sendPictures, .react, .moderate]),
		("Boards", [.readBoards, .startTopics, .writeReplies, .manageBoards]),
		("Accounts and Sysop", [.changePassword, .editProfile, .readConnects, .hideActivity, .invite, .approveAccounts, .pageSysop, .answerPages, .changeSettings, .readEvents]),
	]

	let editor: AccountEditor
	let power: Power

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			VStack(alignment: .leading, spacing: 4) {
				Text("Rights")
					.font(.title3.weight(.semibold))
					.accessibilityAddTraits(.isHeader)

				Group {
					if editor.hasGroup {
						Text("The group decides the rights.")
					} else {
						Text("Automatic rights follow the privileges.")

						if !power.knownRights.allSatisfy(power.canGive) {
							Text("You can only give rights that you have yourself.")
						}
					}

					if editor.boards == nil {
						Text("Single boards can have other rights for this account, which are not shown here.")
					}
				}
				.font(.callout)
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)
			}

			ForEach(Self.groups, id: \.rights) { group in
				VStack(alignment: .leading, spacing: 5) {
					Text(group.title)
						.fontWeight(.semibold)
						.accessibilityAddTraits(.isHeader)

					ForEach(group.rights.filter(power.knownRights.contains), id: \.self, content: row)
				}
			}
		}
		.frame(maxWidth: 480, alignment: .leading)
	}

	private func row(_ right: Right) -> some View {
		HStack(spacing: 12) {
			VStack(alignment: .leading, spacing: 2) {
				Text(right.title)
					.accessibilityHidden(true)

				if let note = right.note {
					Text(note)
						.font(.callout)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
				}
			}

			Spacer(minLength: 0)

			if editor.hasGroup {
				Text(result(of: right))
					.foregroundStyle(.secondary)
					.frame(minHeight: 22)
					.accessibilityLabel(right.title)
					.accessibilityValue(result(of: right))
			} else {
				menu(right)
			}
		}
	}

	private func menu(_ right: Right) -> some View {
		Menu(description(of: editor.setting(of: right), for: right)) {
			ForEach(RightSetting.allCases, id: \.self) { setting in
				Toggle(description(of: setting, for: right), isOn: Binding(get: { editor.setting(of: right) == setting }, set: { _ in editor.set(right, to: setting) }))
					.disabled(!editor.canChoose(setting, for: right, with: power))
			}
		}
		.fixedSize()
		.help(power.canGive(right) ? "" : String(localized: "You can't give this right, because you don't have it."))
		.accessibilityLabel(right.title)
		.accessibilityValue(description(of: editor.setting(of: right), for: right))
		.accessibilityHint(power.canGive(right) ? "" : String(localized: "You can't give this right, because you don't have it."))
	}

	private func description(of setting: RightSetting, for right: Right) -> String {
		switch setting {
		case .given: String(localized: "right.yes")
		case .denied: String(localized: "right.no")
		case .derived: editor.derivedValue(of: right, with: power) ? String(localized: "Automatic: Yes") : String(localized: "Automatic: No")
		}
	}

	private func result(of right: Right) -> String {
		editor.results(in: right, with: power) == true ? String(localized: "right.yes") : String(localized: "right.no")
	}
}

extension Right {
	var title: String {
		switch self {
		case .invite: String(localized: "Create Invitation Codes")
		case .approveAccounts: String(localized: "See and Delete All Codes")
		case .changePassword: String(localized: "Change Own Password")
		case .pageSysop: String(localized: "Page the Sysop")
		case .answerPages: String(localized: "Receive Pages")
		case .readHistory: String(localized: "Read the Whole Stored Chat")
		case .readLatest: String(localized: "Read the Latest Stored Chat")
		case .styleText: String(localized: "Use Formatted Text")
		case .sendPictures: String(localized: "Send Pictures")
		case .editProfile: String(localized: "Change Own Profile")
		case .readConnects: String(localized: "See Last Connects")
		case .hideActivity: String(localized: "Hidden from Activities")
		case .changeSettings: String(localized: "Change Server Settings")
		case .readEvents: String(localized: "Read the Event Log")
		case .react: String(localized: "React with Emoji")
		case .moderate: String(localized: "Delete Entries of Others")
		case .readBoards: String(localized: "Read Boards")
		case .startTopics: String(localized: "Start Topics")
		case .writeReplies: String(localized: "Write Replies")
		case .manageBoards: String(localized: "Manage Boards")
		}
	}

	/// What the title can't say.
	var note: String? {
		self == .hideActivity ? String(localized: "Not listed in Last Connects, and the profile doesn't say when the account was here last.") : nil
	}
}

/// Why an account can't be saved.
struct ObstacleText: View {
	let obstacle: AccountEditor.Obstacle
	let group: String

	var body: some View {
		Label(reason, systemImage: "lock")
			.font(.callout)
			.foregroundStyle(.secondary)
			.lineLimit(3)
			.fixedSize(horizontal: false, vertical: true)
			.help(reason)
	}

	private var reason: String {
		switch obstacle {
		case .privileges: String(localized: "You can't save this account, because it has privileges that you don't have.")
		case .rights(let rights):
			String(localized: "You can't save this account, because it has rights that you don't have: \(rights.map(\.title).formatted(.list(type: .and)))")
		case .limits: String(localized: "You can't save this account, because its limits are higher than yours or missing.")
		case .group: String(localized: "You can't save this account, because the group “\(group.printableLine)” has more rights than you.")
		}
	}
}
