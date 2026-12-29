import SwiftUI
import WiredServerModel

/// What an account may do beyond the privileges: what is set, and what follows from the privileges or the group. Looks
/// like the one of Wired Classic.
struct RightsView: View {
	private static let groups: [(title: LocalizedStringKey, rights: [Right])] = [
		("Chat", Right.chat),
		("Boards", Right.boards),
		("Accounts and Sysop", Right.accounts),
	]

	let accounts: AccountsModel
	let hasGroup: Bool

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			VStack(alignment: .leading, spacing: 4) {
				Text("Rights")
					.font(.title3.weight(.semibold))
					.accessibilityAddTraits(.isHeader)

				Group {
					if hasGroup {
						Text("The group decides the rights.")
					} else {
						Text("Automatic rights follow the privileges.")
					}

					Text("Single boards can have other rights for this account, which are not shown here.")
				}
				.font(.callout)
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)
			}

			ForEach(Self.groups.indices, id: \.self) { index in
				VStack(alignment: .leading, spacing: 5) {
					Text(Self.groups[index].title)
						.fontWeight(.semibold)
						.accessibilityAddTraits(.isHeader)

					ForEach(Self.groups[index].rights, content: row)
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

			if hasGroup {
				Text(description(of: accounts.hasRight(right) ? WCRightGiven : WCRightDenied, for: right))
					.foregroundStyle(.secondary)
					.frame(minHeight: 22)
					.accessibilityLabel(Text(right.title))
					.accessibilityValue(description(of: accounts.hasRight(right) ? WCRightGiven : WCRightDenied, for: right))
			} else {
				Menu(description(of: accounts.setting(of: right), for: right)) {
					ForEach([WCRightDerived, WCRightGiven, WCRightDenied], id: \.rawValue) { setting in
						Toggle(description(of: setting, for: right), isOn: Binding(get: { accounts.setting(of: right) == setting },
							set: { _ in accounts.draft.rights[right.id] = setting }))
					}
				}
				.fixedSize()
				.accessibilityLabel(Text(right.title))
				.accessibilityValue(description(of: accounts.setting(of: right), for: right))
			}
		}
	}

	private func description(of setting: WCRightSetting, for right: Right) -> String {
		switch setting {
		case WCRightGiven: String(localized: "right.yes")
		case WCRightDenied: String(localized: "right.no")
		default: accounts.derives(right) ? String(localized: "Automatic: Yes") : String(localized: "Automatic: No")
		}
	}
}
