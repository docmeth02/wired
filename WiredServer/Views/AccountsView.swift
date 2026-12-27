import SwiftUI

/// The accounts, with the one that is being edited beside them.
struct AccountsView: View {
	let model: ServerModel
	@Bindable var accounts: AccountsModel

	var body: some View {
		HStack(spacing: 0) {
			list
				.frame(width: 200)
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
		List(selection: Binding(get: { accounts.selection }, set: { selection in
			// When it appears, the list on macOS 14 also says what is selected already, which may have changed when the task runs.
			if selection != accounts.selection {
				Task { accounts.select(selection) }
			}
		})) {
			ForEach(accounts.rows) { row in
				AccountRow(name: row.name, isGroup: row.isGroup)
					.listRowSeparator(.hidden)
					.typeSelectEquivalent(Text(verbatim: row.name))
			}
		}
		.listStyle(.inset)
		.accessibilityLabel("Accounts")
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
				Divider()
				RightsView(accounts: accounts, hasGroup: hasGroup)
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			.textFieldStyle(.roundedBorder)
			.padding(.horizontal, 24)
			.padding(.vertical, 18)
		}
		.scrollBounceBehavior(.basedOnSize)
		.onAppear {
			if accounts.startsNaming {
				accounts.startsNaming = false
				isNameFocused = true
			}
		}
	}

	private var identity: some View {
		VStack(alignment: .leading, spacing: 14) {
			AccountHeading(name: draft.name, isGroup: draft.isGroup) {
				VStack(alignment: .leading, spacing: 6) {
					name
					type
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

	/// The heading can be edited, which renames the account.
	private var name: some View {
		TextField("Name", text: $accounts.draft.name, prompt: Text(verbatim: ""))
			.font(.title2.bold())
			.accessibilityLabel("Name")
			.focused($isNameFocused)
			.onSubmit { accounts.applyName() }
			.onChange(of: isNameFocused) {
				if !isNameFocused {
					Task { accounts.applyName() }
				}
			}
	}

	private var type: some View {
		Picker("Type", selection: Binding(get: { draft.isGroup }, set: { isGroup in Task { accounts.selectType(isGroup: isGroup) } })) {
			Text("User").tag(false)
			Text("Group").tag(true)
		}
		.labelsHidden()
		.accessibilityLabel("Type")
		.controlSize(.small)
		.fixedSize()
	}

	/// The group of the account may be missing in the list.
	private var groups: [String] {
		let groups = accounts.groupNames

		return draft.group.isEmpty || groups.contains(draft.group) ? groups : groups + [draft.group]
	}

	private var privilegesHeader: some View {
		PrivilegesHeader(hasGroup: hasGroup) {
			accounts.draft.privileges.formUnion((Privilege.basic + Privilege.files + Privilege.users).map(\.id))
		}
	}

	private var privileges: some View {
		PrivilegeColumns(basic: column("Basic", Privilege.basic), files: column("Files and Folders", Privilege.files),
			users: column("Users and Groups", Privilege.users))
			.disabled(hasGroup)
	}

	private func column(_ title: LocalizedStringKey, _ privileges: [Privilege]) -> some View {
		PrivilegeColumn(title) {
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
