import SwiftUI

/// The accounts, with the one that is being edited beside them.
struct AccountsView: View {
	let model: ServerModel
	@Bindable var accounts: AccountsModel

	var body: some View {
		HStack(spacing: 0) {
			list
				.frame(width: 190)
			Divider()

			Group {
				if let selection = accounts.selection {
					AccountForm(accounts: accounts)
						.id(selection)
				} else {
					ContentUnavailableView("No Account Selected", systemImage: "person.crop.circle")
				}
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
		}
		.background(Color(nsColor: .textBackgroundColor))
		.toolbar {
			ToolbarItemGroup {
				Button("Delete Account", systemImage: "trash") { accounts.delete() }
					.help("Delete Account")
					.disabled(accounts.selection == nil)
				Button("New Account", systemImage: "plus") { accounts.add() }
					.labelStyle(.titleAndIcon)
					.disabled(!model.isLoaded)
			}
		}
	}

	private var list: some View {
		List(selection: Binding(get: { accounts.selection }, set: { selection in Task { accounts.select(selection) } })) {
			ForEach(accounts.rows) { row in
				AccountRow(row: row)
					.listRowSeparator(.hidden)
					.typeSelectEquivalent(Text(verbatim: row.name))
			}
		}
		.listStyle(.inset)
		.accessibilityLabel("Accounts")
	}
}

private struct AccountRow: View {
	let row: AccountsModel.Row

	var body: some View {
		HStack(spacing: 9) {
			if row.isGroup {
				Image(systemName: "person.2")
					.foregroundStyle(.tint)
					.frame(width: 22)
					.accessibilityHidden(true)
			} else {
				AvatarView(nick: row.name, size: 22)
			}

			Text(row.name)
				.lineLimit(1)

			if row.isGroup {
				Spacer()
				Text("Group")
					.font(.callout)
					.foregroundStyle(.secondary)
			}
		}
		.padding(.vertical, 3)
		.accessibilityElement(children: .combine)
	}
}

private struct AccountForm: View {
	@Bindable var accounts: AccountsModel

	@FocusState private var isNameFocused: Bool

	private var draft: AccountsModel.Draft { accounts.draft }
	private var hasGroup: Bool { !draft.isGroup && !draft.group.isEmpty }

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 20) {
				identity
				Divider()
				privilegesHeader
				privileges
				limits
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			.textFieldStyle(.roundedBorder)
			.padding(.horizontal, 24)
			.padding(.vertical, 18)
		}
		.scrollBounceBehavior(.basedOnSize)
		.onChange(of: accounts.additions) { isNameFocused = true }
	}

	private var identity: some View {
		VStack(alignment: .leading, spacing: 14) {
			HStack(alignment: .top, spacing: 14) {
				LabeledField("Type") {
					Picker("Type", selection: Binding(get: { draft.isGroup }, set: { isGroup in Task { accounts.selectType(isGroup: isGroup) } })) {
						Text("User").tag(false)
						Text("Group").tag(true)
					}
					.labelsHidden()
					.accessibilityLabel("Type")
				}
				.fixedSize()

				LabeledField("Name") {
					TextField("Name", text: $accounts.draft.name, prompt: Text(verbatim: ""))
						.accessibilityLabel("Name")
						.focused($isNameFocused)
						.onSubmit { accounts.applyName() }
						.onChange(of: isNameFocused) {
							if !isNameFocused {
								Task { accounts.applyName() }
							}
						}
				}
			}

			if !draft.isGroup {
				HStack(alignment: .top, spacing: 14) {
					LabeledField("Password") {
						SecureField("Password", text: $accounts.draft.password, prompt: Text("No password"))
							.accessibilityLabel("Password")
					}
					.frame(maxWidth: .infinity)

					LabeledField("Group") {
						Picker("Group", selection: Binding(get: { draft.group }, set: { accounts.selectGroup($0) })) {
							Text("None").tag("")

							ForEach(groups, id: \.self) { group in
								Text(group).tag(group)
							}
						}
						.labelsHidden()
						.accessibilityLabel("Group")
					}
					.frame(maxWidth: .infinity, alignment: .leading)
				}
			}
		}
		.frame(maxWidth: 480)
	}

	/// The group of the account may be missing in the list.
	private var groups: [String] {
		let groups = accounts.groupNames

		return draft.group.isEmpty || groups.contains(draft.group) ? groups : groups + [draft.group]
	}

	private var privilegesHeader: some View {
		VStack(alignment: .leading, spacing: 4) {
			Text("Privileges")
				.font(.title3.weight(.semibold))
				.accessibilityAddTraits(.isHeader)

			if hasGroup {
				Text("The group decides the privileges.")
					.font(.callout)
					.foregroundStyle(.secondary)
			}
		}
	}

	/// As many columns as have room for the longest name, so that all rows have the same height.
	private var privileges: some View {
		let basic = column("Basic", Privilege.basic)
		let files = column("Files and Folders", Privilege.files)
		let users = column("Users and Groups", Privilege.users)

		return ViewThatFits(in: .horizontal) {
			HStack(alignment: .top, spacing: 32) {
				basic
				files
				users
			}
			.fixedSize()

			HStack(alignment: .top, spacing: 24) {
				VStack(alignment: .leading, spacing: 18) {
					basic
					files
				}

				users
			}
			.fixedSize()

			VStack(alignment: .leading, spacing: 18) {
				basic
				files
				users
			}
		}
		.disabled(hasGroup)
	}

	private func column(_ title: LocalizedStringKey, _ privileges: [Privilege]) -> some View {
		VStack(alignment: .leading, spacing: 7) {
			Text(title)
				.fontWeight(.semibold)
				.accessibilityAddTraits(.isHeader)

			ForEach(privileges) { privilege in
				Toggle(isOn: Binding(get: { draft.privileges.contains(privilege.id) }, set: { isOn in
					if isOn {
						accounts.draft.privileges.insert(privilege.id)
					} else {
						accounts.draft.privileges.remove(privilege.id)
					}
				})) {
					Text(privilege.title)
				}
			}
		}
	}

	private var limits: some View {
		HStack(alignment: .bottom, spacing: 14) {
			LabeledField("Download limit in KB/s") {
				TextField("Download limit in KB/s", text: $accounts.draft.downloadSpeed, prompt: Text("No limit"))
					.accessibilityLabel("Download limit in KB/s")
			}

			LabeledField("Upload limit in KB/s") {
				TextField("Upload limit in KB/s", text: $accounts.draft.uploadSpeed, prompt: Text("No limit"))
					.accessibilityLabel("Upload limit in KB/s")
			}
		}
		.frame(maxWidth: 480)
		.disabled(hasGroup)
	}
}
