import SwiftUI

/// The accounts of a server, with the one that is being edited beside them.
struct AccountsView: View {
	let session: Session
	@Bindable var accounts: Accounts

	var body: some View {
		HStack(spacing: 0) {
			list
				.frame(width: 230)
			Divider()

			Group {
				if let editor = accounts.editor {
					AccountForm(session: session, accounts: accounts, editor: editor)
						.id(ObjectIdentifier(editor))
				} else {
					placeholder
						.foregroundStyle(.secondary)
				}
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
		}
		.background(Color(nsColor: .textBackgroundColor))
		.navigationTitle("Accounts")
		.navigationSubtitle(summary)
		.toolbar {
			ToolbarItemGroup {
				Button("Reload", systemImage: "arrow.clockwise") { accounts.load() }
					.help("Load the list of accounts again")
					.disabled(!accounts.canList)
				Button("Delete Account", systemImage: "trash") { askToDelete(accounts.selection) }
					.help("Delete the selected accounts")
					.disabled(!accounts.canDelete)
				Button("New Account", systemImage: "plus") { accounts.go(to: .create) }
					.labelStyle(.titleAndIcon)
					.disabled(!accounts.canCreate)
			}
		}
		.onChange(of: accounts.canList, initial: true) { accounts.loadIfNeeded() }
		.modifier(AccountQuestions(accounts: accounts))
	}

	private var summary: String {
		let groupCount = accounts.groups.count

		return accounts.list.isEmpty ? "" :
			[String(localized: "\(accounts.list.count - groupCount) users"), String(localized: "\(groupCount) groups")].joinedPhrases
	}

	private var list: some View {
		List(selection: Binding(get: { accounts.selection }, set: { accounts.go(to: .select($0)) })) {
			ForEach(accounts.list, id: \.self) { account in
				AccountRow(account: account, icon: session.icon(of: account))
					.listRowSeparator(.hidden)
					.typeSelectEquivalent(Text(verbatim: account.name))
			}
		}
		.listStyle(.inset)
		.accessibilityLabel("Accounts")
		.focusedOnOpening()
		.overlay {
			if accounts.isLoading, accounts.list.isEmpty {
				LoadingView()
			}
		}
		.contextMenu(forSelectionType: AccountID.self) { selection in
			if !selection.isEmpty {
				Button("Delete…", role: .destructive) { askToDelete(selection) }
					.disabled(!accounts.mayDelete)
			}
		}
		.onDeleteCommand(perform: accounts.canDelete ? { askToDelete(accounts.selection) } : nil)
	}

	@ViewBuilder
	private var placeholder: some View {
		if accounts.selection.count > 1 {
			Text("\(accounts.selection.count) accounts selected")
		} else if accounts.selection.count == 1, accounts.canList {
			LoadingView()
				.controlSize(.small)
		} else if session.isConnected, !accounts.canList {
			Text("You may not see the accounts of this server.")
		} else {
			Text("No account selected")
		}
	}

	private func askToDelete(_ selection: Set<AccountID>) {
		accounts.question = .delete(accounts.list.filter(selection.contains))
	}
}

private extension Session {
	func icon(of account: AccountID) -> Icon? {
		account.kind == .user ? icon(ofLogin: account.name) : nil
	}
}

private struct AccountPicture: View {
	let account: AccountID
	let icon: Icon?
	let size: CGFloat

	var body: some View {
		switch account.kind {
		case .user:
			AvatarView(nick: account.name, icon: icon, size: size)
		case .group:
			Image(systemName: "person.2")
				.font(.system(size: size * 0.6))
				.foregroundStyle(.tint)
				.frame(width: size, height: size)
				.accessibilityHidden(true)
		}
	}
}

private struct AccountRow: View {
	let account: AccountID
	let icon: Icon?

	var body: some View {
		HStack(spacing: 9) {
			AccountPicture(account: account, icon: icon, size: 22)

			Text(account.name.printableLine)
				.lineLimit(1)

			if account.kind == .group {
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

/// Asks before changes or accounts are lost.
private struct AccountQuestions: ViewModifier {
	@Bindable var accounts: Accounts

	func body(content: Content) -> some View {
		content
			.alert(title, isPresented: isPresented, presenting: accounts.question) { question in
				switch question {
				case .unsaved(let next):
					Button("Save") { accounts.save(andGoTo: next) }
						.disabled(!accounts.canSave)
					Button("Don't Save", role: .destructive) { accounts.discard(andGoTo: next) }
				case .conflict(let account):
					Button("Overwrite", role: .destructive) { accounts.save(overwriting: true) }
					Button("Show the Other Version") { accounts.edit(account) }
				case .delete(let selection):
					Button("Delete", role: .destructive) { accounts.delete(selection) }
				}

				Button("Cancel", role: .cancel) {}
			} message: { question in
				switch question {
				case .unsaved: Text("Your changes will be lost if you don't save them.")
				case .conflict: Text("If you overwrite the account, the changes of the other person are lost.")
				case .delete: Text("This cannot be undone.")
				}
			}
	}

	private var title: String {
		switch accounts.question {
		case .unsaved:
			String(localized: "Do you want to save the changes of “\(accounts.editor?.id.name ?? "")”?")
		case .conflict(let account):
			String(localized: "Someone else has changed “\(account.id.name)” meanwhile")
		case .delete(let selection) where selection.count == 1:
			String(localized: "Are you sure you want to delete “\(selection[0].name.printableLine)”?")
		case .delete(let selection):
			String(localized: "Are you sure you want to delete \(selection.count) accounts?")
		case nil:
			""
		}
	}

	private var isPresented: Binding<Bool> {
		Binding(get: { accounts.question != nil }, set: { newValue in
			if !newValue {
				accounts.question = nil
			}
		})
	}
}

private struct AccountForm: View {
	private typealias Privilege = (title: LocalizedStringKey, keyPath: WritableKeyPath<Privileges, Bool>)

	private static let basic: [Privilege] = [
		("Get User Info", \.getUserInfo), ("Broadcast", \.broadcast), ("Set Topic", \.setTopic), ("Post News", \.postNews),
		("Clear News", \.clearNews),
	]
	// Three of them have the names of buttons in English, but not in all languages.
	private static let files: [Privilege] = [
		("privilege.download", \.download), ("privilege.upload", \.upload), ("Upload Anywhere", \.uploadAnywhere), ("View Drop Boxes", \.viewDropBoxes),
		("Create Folders", \.createFolders), ("Move & Change", \.alterFiles), ("privilege.delete", \.deleteFiles),
	]
	private static let users: [Privilege] = [
		("Create Accounts", \.createAccounts), ("Edit Accounts", \.editAccounts), ("Delete Accounts", \.deleteAccounts),
		("Elevate Privileges", \.elevatePrivileges), ("Kick Users", \.kickUsers), ("Ban Users", \.banUsers),
		("Cannot Be Kicked", \.cannotBeKicked),
	]

	let session: Session
	let accounts: Accounts
	@Bindable var editor: AccountEditor

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			ScrollView {
				VStack(alignment: .leading, spacing: 20) {
					identity
					Divider()
					privilegesHeader

					if editor.privileges != nil {
						privileges
						limits
					} else if editor.isGroupUnavailable {
						HStack {
							Text("The privileges of the group could not be loaded.")
								.foregroundStyle(.secondary)
							Button("Try Again", action: accounts.readGroup)
						}
					} else {
						LoadingView()
							.controlSize(.small)
							.frame(maxWidth: .infinity)
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.textFieldStyle(.roundedBorder)
				.disabled(!session.isConnected || accounts.isSaving)
				.padding(.horizontal, 24)
				.padding(.vertical, 18)
			}
			.scrollBounceBehavior(.basedOnSize)

			Divider()
			buttons
		}
		.onChange(of: editor.group) { accounts.readGroup() }
	}

	private var identity: some View {
		VStack(alignment: .leading, spacing: 14) {
			if editor.isNew {
				HStack(alignment: .top, spacing: 14) {
					LabeledField("Type") {
						Picker("Type", selection: $editor.id.kind) {
							Text("User").tag(AccountID.Kind.user)
							Text("Group").tag(AccountID.Kind.group)
						}
						.labelsHidden()
					}
					.fixedSize()

					LabeledField("Name") {
						TextField("Name", text: $editor.id.name, prompt: Text(verbatim: ""))
							.accessibilityLabel("Name")
					}
				}
			} else {
				heading
			}

			if editor.id.kind == .user {
				HStack(alignment: .top, spacing: 14) {
					LabeledField("Password") {
						PasswordField(change: $editor.passwordChange, isSet: editor.hadPassword)
					}
					.frame(maxWidth: .infinity)

					LabeledField("Group") {
						Picker("Group", selection: $editor.group) {
							Text("None").tag("")

							ForEach(groups, id: \.self) { group in
								Text(group.printableLine).tag(group)
							}
						}
						.labelsHidden()
					}
					.frame(maxWidth: .infinity, alignment: .leading)
				}
			}
		}
		.frame(maxWidth: 480)
	}

	/// The name of an account that exists can't be changed.
	private var heading: some View {
		HStack(spacing: 12) {
			AccountPicture(account: editor.id, icon: session.icon(of: editor.id), size: 44)

			VStack(alignment: .leading, spacing: 0) {
				Text(editor.id.name.printableLine)
					.font(.title2.bold())
					.lineLimit(1)
					.truncationMode(.middle)
					.help(editor.id.name.printableLine)
					.accessibilityAddTraits(.isHeader)
				Text(editor.id.kind == .user ? "User" : "Group")
					.font(.callout)
					.foregroundStyle(.secondary)
			}

			Spacer(minLength: 0)
		}
	}

	/// The group of the account may be missing in the list.
	private var groups: [String] {
		let groups = accounts.groups

		return editor.group.isEmpty || groups.contains(editor.group) ? groups : groups + [editor.group]
	}

	private var privilegesHeader: some View {
		VStack(alignment: .leading, spacing: 4) {
			HStack(spacing: 14) {
				Text("Privileges")
					.font(.title3.weight(.semibold))
					.accessibilityAddTraits(.isHeader)

				if !editor.hasGroup {
					Button("Select All", action: selectAll)
						.controlSize(.small)
				}
			}

			if editor.hasGroup {
				Text("The group decides the privileges.")
					.font(.callout)
					.foregroundStyle(.secondary)
			}
		}
	}

	/// As many columns as have room for the longest name, so that all rows have the same height.
	private var privileges: some View {
		let basic = privileges("Basic", Self.basic)
		let files = privileges("Files and Folders", Self.files)
		let users = privileges("Users and Groups", Self.users)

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
	}

	private func privileges(_ title: LocalizedStringKey, _ privileges: [Privilege]) -> some View {
		VStack(alignment: .leading, spacing: 7) {
			Text(title)
				.fontWeight(.semibold)
				.accessibilityAddTraits(.isHeader)

			ForEach(privileges, id: \.keyPath) { privilege in
				Toggle(privilege.title, isOn: Binding(
					get: { editor.privileges?[keyPath: privilege.keyPath] == true },
					set: { editor.set(privilege.keyPath, to: $0) }))
					.disabled(!editor.canChange(privilege.keyPath, with: session.privileges))
			}
		}
	}

	private func selectAll() {
		for privilege in Self.basic + Self.files + Self.users where editor.canChange(privilege.keyPath, with: session.privileges) {
			editor.set(privilege.keyPath, to: true)
		}
	}

	private var limits: some View {
		HStack(alignment: .bottom, spacing: 14) {
			LabeledField("Download limit in KB/s") {
				limit("Download limit in KB/s", $editor.downloadLimit, ofGroup: editor.groupPrivileges?.downloadSpeedLimit)
			}

			LabeledField("Upload limit in KB/s") {
				limit("Upload limit in KB/s", $editor.uploadLimit, ofGroup: editor.groupPrivileges?.uploadSpeedLimit)
			}
		}
		.frame(maxWidth: 480)
	}

	private func limit(_ title: LocalizedStringKey, _ text: Binding<String>, ofGroup groupLimit: UInt32?) -> some View {
		TextField(title, text: editor.hasGroup ? .constant(groupLimit.map(SpeedLimit.text) ?? "") : text, prompt: Text("No limit"))
			.accessibilityLabel(title)
			.disabled(!editor.canChangeLimits(with: session.privileges))
	}

	private var buttons: some View {
		HStack {
			Spacer()

			if accounts.isSaving {
				LoadingView()
					.controlSize(.small)
			}

			Button("Cancel", role: .cancel, action: accounts.revert)
				.keyboardShortcut(.cancelAction)
				.disabled(accounts.isSaving || !editor.isNew && !editor.hasChanges)
			Button(editor.isNew ? "Create" : "Save") { accounts.save() }
				.buttonStyle(.borderedProminent)
				.keyboardShortcut("s", modifiers: .command)
				.disabled(!accounts.canSave)
		}
		.padding(.horizontal, 24)
		.padding(.vertical, 12)
	}
}
