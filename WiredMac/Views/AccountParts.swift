import SwiftUI

// What the accounts look like. Shared with Wired Classic Server, so it must not use the model.

/// The picture of a user, or the symbol of a group.
struct AccountPicture: View {
	let name: String
	let isGroup: Bool
	var icon: Icon?
	let size: CGFloat

	var body: some View {
		if isGroup {
			Image(systemName: "person.2")
				.font(.system(size: size * 0.6))
				.foregroundStyle(.tint)
				.frame(width: size, height: size)
				.accessibilityHidden(true)
		} else {
			AvatarView(nick: name, icon: icon, size: size)
		}
	}
}

/// An account in the list.
struct AccountRow: View {
	let name: String
	let isGroup: Bool
	var icon: Icon?

	var body: some View {
		HStack(spacing: 9) {
			AccountPicture(name: name, isGroup: isGroup, icon: icon, size: 22)

			Text(name)
				.lineLimit(1)

			if isGroup {
				Spacer()
				Text("Group")
					.font(.callout)
					.foregroundStyle(.secondary)
					.fixedSize()
			}
		}
		.padding(.vertical, 3)
		.accessibilityElement(children: .combine)
	}
}

/// The large picture of an account that exists, with its name beside it.
struct AccountHeading<Name: View>: View {
	let name: String
	let isGroup: Bool
	var icon: Icon?
	@ViewBuilder let content: Name

	var body: some View {
		HStack(spacing: 12) {
			AccountPicture(name: name, isGroup: isGroup, icon: icon, size: 44)
			content
			Spacer(minLength: 0)
		}
	}
}

/// The title of the privileges, with a button that selects all of them unless the group decides them.
struct PrivilegesHeader: View {
	let hasGroup: Bool
	let selectAll: () -> Void

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			HStack(spacing: 14) {
				Text("Privileges")
					.font(.title3.weight(.semibold))
					.accessibilityAddTraits(.isHeader)

				if !hasGroup {
					Button("Select All", action: selectAll)
						.controlSize(.small)
				}
			}

			if hasGroup {
				Text("The group decides the privileges.")
					.font(.callout)
					.foregroundStyle(.secondary)
			}
		}
	}
}

/// Three kinds of privileges in as many columns as have room for the longest name, so that all rows have the same
/// height.
struct PrivilegeColumns<Basic: View, Files: View, Users: View>: View {
	let basic: Basic
	let files: Files
	let users: Users

	var body: some View {
		ViewThatFits(in: .horizontal) {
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
}

/// One kind of privileges under its title.
struct PrivilegeColumn<Toggles: View>: View {
	private let title: LocalizedStringKey
	private let toggles: Toggles

	init(_ title: LocalizedStringKey, @ViewBuilder toggles: () -> Toggles) {
		self.title = title
		self.toggles = toggles()
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 7) {
			Text(title)
				.fontWeight(.semibold)
				.accessibilityAddTraits(.isHeader)
			toggles
		}
	}
}
