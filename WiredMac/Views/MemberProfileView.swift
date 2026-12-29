import SwiftUI

/// Opens the profile of somebody who has one.
struct ProfileButton: View {
	let model: AppModel
	/// See `ListedSession`.
	private(set) weak var session: Session?
	let nick: String
	let login: String
	let isMember: Bool?

	var body: some View {
		if session?.hasProfile(isMember: isMember) == true {
			Button("Show Profile") { session.map { model.sheet = .profile($0, login: login, nick: nick) } }
		}
	}
}

/// The profile of a member, which its owner can change.
struct MemberProfileView: View {
	let session: Session
	let login: String
	let nick: String

	@State private var profile: MemberProfile?
	/// Exists while the owner edits the profile.
	@State private var editor: ProfileEditor?
	@State private var problem: String?
	@State private var isSaving = false
	@Environment(\.dismiss) private var dismiss

	init(session: Session, login: String, nick: String, draft: ProfileDraft? = nil) {
		self.session = session
		self.login = login
		self.nick = nick
		_editor = State(initialValue: draft.map(ProfileEditor.init))
	}

	var body: some View {
		SheetFrame("Profile", width: .text) {
			if let editor {
				ProfileForm(session: session, nick: nick, editor: editor)
					.disabled(isSaving)
			} else if let profile {
				ScrollView {
					ProfileContent(profile: profile, nick: nick, isOwn: isOwn, isHiddenByServer: session.isHiddenByServer)
				}
				.scrollBounceBehavior(.basedOnSize)
				.frame(maxHeight: 420)
				.fixedSize(horizontal: false, vertical: true)
			} else if problem == nil {
				LoadingView()
					.frame(maxWidth: .infinity, minHeight: 80)
			}

			ProblemText(draftProblem ?? problem)
		} buttons: {
			if editor != nil {
				Button("Cancel", role: .cancel) { (editor, problem) = (nil, nil) }
					.keyboardShortcut(.cancelAction)
					.disabled(isSaving)
				Button("Save", action: save)
					.keyboardShortcut(.return, modifiers: .command)
					.buttonStyle(.borderedProminent)
					.disabled(isSaving || !session.isConnected || draftProblem != nil)
			} else {
				if isOwn, session.canEditProfile || !session.isHiddenByServer, let profile {
					Button("Edit…") { editor = ProfileEditor(ProfileDraft(profile)) }
						.disabled(!session.isConnected)
				}

				Button("Done") { dismiss() }
					.keyboardShortcut(.defaultAction)
			}
		}
		.interactiveDismissDisabled(isSaving || editor != nil)
		.task { await load() }
	}

	private var isOwn: Bool {
		session.isOwnAccount(login, isMember: true)
	}

	private var draftProblem: String? {
		editor?.draft.problem(in: session)
	}

	private func load() async {
		do {
			profile = try await session.profile(of: login)
			problem = nil
		} catch let error as ServerError where error.code == .notFound {
			problem = String(localized: "This account doesn't exist any more.")
		} catch {
			problem = error.reasonOrTitle
		}
	}

	private func save() {
		guard let editor, let profile else { return }

		let changes = editor.draft.changes(from: profile, in: session)

		guard !changes.isEmpty else { return self.editor = nil }

		isSaving = true

		Task {
			do {
				try await session.perform([.setProfile(changes)])
				self.editor = nil
				await load()
			} catch {
				problem = error.reasonOrTitle
			}

			isSaving = false
		}
	}
}

/// What the owner of a profile has typed.
struct ProfileDraft: Equatable {
	struct Link: Hashable, Identifiable {
		let id = UUID()
		var name = ""
		var address = ""

		var isEmpty: Bool { (name + address).allSatisfy(\.isWhitespace) }
		var usedName: String { name.trimmingCharacters(in: .whitespaces) }
	}

	var text: FormattedText
	var image: Data?
	var links: [Link]
	var isHidden: Bool

	init(_ profile: MemberProfile) {
		text = profile.text
		image = profile.image
		links = profile.links.map { Link(name: $0.name, address: $0.address.string) }
		isHidden = profile.isHidden == true
	}

	/// The links that are filled in, or `nil` if an address can't be used.
	private var validLinks: [ProfileLink]? {
		let filled = links.filter { !$0.isEmpty }
		let valid = filled.compactMap { link in
			LinkAddress(typed: link.address).map { address in
				ProfileLink(name: link.usedName.isEmpty ? address.shownString.prefix(bytes: MemberProfile.maximumNameLength) : link.usedName, address: address)
			}
		}

		return valid.count == filled.count ? valid : nil
	}

	@MainActor
	func problem(in session: Session) -> String? {
		if text.plain().string.utf8.count > MemberProfile.maximumTextLength {
			String(localized: "The text is too long.")
		} else if let problem = session.formattingProblem(of: text) {
			problem
		} else if validLinks == nil {
			String(localized: "A link needs a complete web or Wired address.")
		} else if links.contains(where: { $0.usedName.utf8.count > MemberProfile.maximumNameLength }) {
			String(localized: "The name of a link is too long.")
		} else {
			nil
		}
	}

	/// What the server takes from this user now.
	@MainActor
	func changes(from profile: MemberProfile, in session: Session) -> ProfileChanges {
		var changes = changes(from: profile, onlyHidden: !session.canEditProfile)

		changes.text = changes.text.map(session.usable)

		// The own choice is not shown then.
		if session.isHiddenByServer {
			changes.isHidden = nil
		}

		return changes
	}

	/// `onlyHidden` leaves out everything that a member without the right can't change.
	func changes(from profile: MemberProfile, onlyHidden: Bool) -> ProfileChanges {
		var changes = ProfileChanges()

		if isHidden != (profile.isHidden == true) {
			changes.isHidden = isHidden
		}

		guard !onlyHidden else { return changes }

		if text != profile.text {
			changes.text = text
		}

		if image != profile.image {
			changes.image = image ?? Data()
		}

		if let links = validLinks, links != profile.links {
			changes.links = links
		}

		return changes
	}
}

/// Keeps the draft for the fields, which SwiftUI may still read once after they were removed.
@MainActor @Observable
private final class ProfileEditor {
	var draft: ProfileDraft

	init(_ draft: ProfileDraft) {
		self.draft = draft
	}
}

private struct ProfileContent: View {
	let profile: MemberProfile
	let nick: String
	let isOwn: Bool
	/// Whether this is so for the user of this client.
	let isHiddenByServer: Bool

	@Environment(\.openURL) private var openURL
	@Environment(LinkOpener.self) private var opener: LinkOpener?

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			HStack(spacing: 14) {
				AvatarView(nick: nick, icon: profile.image.flatMap(Icon.ofProfile), size: 96)

				VStack(alignment: .leading, spacing: 2) {
					Text(nick)
						.font(.system(size: 20, weight: .semibold))
						.lineLimit(2)

					// The nick is of the moment, and the login belongs to the profile.
					if profile.login != nick {
						Text(profile.login)
							.foregroundStyle(.secondary)
							.lineLimit(1)
					}
				}
				.textSelection(.enabled)
			}

			if !profile.text.isEmpty {
				LinkedText(text: profile.text)
			} else if isOwn {
				Text("You have not written anything about yourself yet.")
					.foregroundStyle(.secondary)
			}

			if !profile.links.isEmpty {
				VStack(alignment: .leading, spacing: 6) {
					ForEach(profile.links.indices, id: \.self) { index in
						let link = profile.links[index]

						Button { open(link) } label: {
							Label(link.name, systemImage: "link")
								.lineLimit(1)
						}
						.buttonStyle(.link)
						.help(link.address.shownString)
					}
				}
			}

			if profile.since != nil || profile.seen != nil || isOwn {
				DetailGrid {
					if let since = profile.since {
						DetailRow("Member since", since.formatted(date: .long, time: .omitted))
					}

					if let seen = profile.seen {
						DetailRow("Last here", seen.relativeDescription)
					}

					if isOwn, let isHidden = profile.isHidden {
						DetailRow("Last Connects", isHiddenByServer ? String(localized: "The server doesn't list you") : isHidden ? String(localized: "You are not listed") : String(localized: "You are listed"))
					}
				}
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}

	private func open(_ link: ProfileLink) {
		if let opener {
			opener.open(link.address, text: link.name, with: openURL)
		}
	}
}

private struct ProfileForm: View {
	let session: Session
	let nick: String
	@Bindable var editor: ProfileEditor

	@State private var choosesPicture = false
	@State private var isUnreadable = false

	var body: some View {
		if session.canEditProfile {
			HStack(spacing: 14) {
				AvatarView(nick: nick, icon: editor.draft.image.flatMap(Icon.ofProfile), size: 64)
				Button("Choose Picture…") { choosesPicture = true }
					.disabled(session.agreement?.parameters.imageSize ?? 0 == 0)

				if editor.draft.image != nil {
					Button("Remove Picture") { editor.draft.image = nil }
				}
			}
			.fileImporter(isPresented: $choosesPicture, allowedContentTypes: [.image]) { result in
				guard let url = try? result.get() else { return }

				Task { await read(url) }
			}
			.alert("The picture can't be read", isPresented: $isUnreadable) {}

			LabeledField("About You") {
				InputField(text: $editor.draft.text, prompt: String(localized: "What others may know about you"), takesFormatting: session.takesFormatting,
					insets: EdgeInsets(), heights: 90...200, sendsWithReturn: false) { _ in false }
			}

			LabeledField("Links") {
				VStack(alignment: .leading, spacing: 8) {
					ForEach(editor.draft.links) { link in
						let binding = $editor.draft.links[like: link]

						HStack(spacing: 8) {
							TextField("Name", text: binding.name, prompt: Text("Name"))
								.accessibilityLabel("Name of the link")
								.frame(width: 140)
							TextField("Address", text: binding.address, prompt: Text(verbatim: "https://www.example.com"))
								.accessibilityLabel("Address of the link")
							Button("Remove Link", systemImage: "minus.circle") { editor.draft.links.removeAll { $0.id == link.id } }
								.labelStyle(.iconOnly)
								.buttonStyle(.borderless)
								.help("Remove Link")
						}
					}

					if editor.draft.links.count < MemberProfile.maximumLinks {
						Button("Add Link", systemImage: "plus") { editor.draft.links.append(ProfileDraft.Link()) }
							.buttonStyle(.borderless)
					}
				}
			}
		} else if !session.isHiddenByServer {
			Text("You may only change whether you are listed.")
				.foregroundStyle(.secondary)
		}

		VStack(alignment: .leading, spacing: 4) {
			Toggle("Don't list me in the last connects", isOn: session.isHiddenByServer ? .constant(true) : $editor.draft.isHidden)
				.disabled(session.isHiddenByServer)

			if session.isHiddenByServer {
				Text("The server hides your account. Your own choice stays as it is.")
					.font(.callout)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
	}

	private func read(_ url: URL) async {
		if let data = await Icon.profileData(from: url, maximumBytes: session.agreement?.parameters.imageSize ?? 0) {
			editor.draft.image = data
		} else {
			isUnreadable = true
		}
	}
}
