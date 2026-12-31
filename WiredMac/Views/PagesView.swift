import SwiftUI

/// The pages to the sysop, which all who run the server share.
struct PagesView: View {
	let model: AppModel
	let session: Session
	@Bindable var pages: StoredPages

	var body: some View {
		List(pages.canList ? pages.list : [], selection: Binding(in: pages, \.selection, none: [])) { page in
			PageRow(page: page, icon: session.icon(ofAuthor: page.nick, login: page.login, isMember: page.isMember), isUnread: pages.isUnread(page))
				.typeSelectEquivalent(Text(verbatim: page.nick))
		}
		.listStyle(.inset)
		.accessibilityLabel("Sysop Pages")
		.focusedOnOpening()
		.overlay { placeholder }
		.contextMenu(forSelectionType: StoredPage.ID.self) { selection in
			let selected = pages.list.filter { selection.contains($0.id) }

			if !selected.isEmpty {
				answerButton(selected)
				Button("Copy") { copy(selected.map(\.text)) }
				Button("Delete for Everybody…", role: .destructive) { pages.deletion = selected }
			}
		}
		.onDeleteCommand(perform: canDelete ? { pages.deletion = pages.selectedPages } : nil)
		.navigationSubtitle(pages.canList && !pages.list.isEmpty ? String(localized: "\(pages.list.count) pages") : "")
		.toolbar {
			ToolbarItemGroup {
				Button("Reload", systemImage: "arrow.clockwise") { pages.load() }
					.help("Load the pages again")
					.disabled(!pages.canList)
				Button("Delete Page", systemImage: "trash") { pages.deletion = pages.selectedPages }
					.help("Delete the selected pages for everybody who answers them")
					.disabled(!canDelete)
				answerButton(pages.selectedPages)
					.labelStyle(.titleAndIcon)
			}
		}
		.modifier(DeletionQuestion(items: $pages.deletion, title: { pages in
			pages.count == 1 ? String(localized: "Are you sure you want to delete the page of \(pages[0].nick)?") :
				String(localized: "Are you sure you want to delete \(pages.count) pages?")
		}, message: "They disappear for everybody who answers pages.", delete: pages.delete))
		// Others may have deleted some.
		.onAppear(perform: pages.load)
	}

	private var canDelete: Bool {
		pages.canList && !pages.selectedPages.isEmpty
	}

	/// Writes to the user, who has to be on the server.
	private func answerButton(_ selected: [StoredPage]) -> some View {
		let person = selected.count == 1 ? session.person(nick: selected[0].nick, login: selected[0].login) : nil

		return Button("Send Message", systemImage: "square.and.pencil") { person.map(session.showConversation) }
			.disabled(person.map(session.canWrite) != true)
	}

	@ViewBuilder
	private var placeholder: some View {
		if !pages.canList {
			if session.isConnected {
				Text("You may not see the pages of this server.")
					.foregroundStyle(.secondary)
			}
		} else if pages.list.isEmpty {
			if pages.isLoading {
				LoadingView()
			} else {
				ContentUnavailableView("No Pages", systemImage: "bell", description: Text("Users can page those who run this server. All of them see the pages here, until somebody deletes them."))
			}
		}
	}
}

private struct PageRow: View {
	let page: StoredPage
	let icon: Icon?
	let isUnread: Bool

	var body: some View {
		HStack(alignment: .top, spacing: 12) {
			AvatarView(nick: page.nick, icon: icon, size: 32)

			VStack(alignment: .leading, spacing: 3) {
				HStack(alignment: .firstTextBaseline, spacing: 7) {
					Text(page.nick)
						.fontWeight(.semibold)

					// Apart from the nick, which could say the same.
					Text([page.login == Credentials.guest ? nil : page.login, page.isMember.map(Person.description)].compactMap(\.self).joinedPhrases)
						.font(.callout)
						.foregroundStyle(.secondary)
					Spacer(minLength: 0)
					Text(page.date.relativeDescription)
						.font(.callout)
						.foregroundStyle(.secondary)
						.fixedSize()
				}
				.lineLimit(1)

				Text(page.text)
					.fixedSize(horizontal: false, vertical: true)
			}

			if isUnread {
				Circle()
					.fill(.tint)
					.frame(width: 8, height: 8)
					.padding(.top, 5)
					.accessibilityLabel("Unread")
			}
		}
		.padding(.vertical, 6)
		.accessibilityElement(children: .combine)
	}
}

/// Asks before something is deleted.
struct DeletionQuestion<Item>: ViewModifier {
	@Binding var items: [Item]?
	let title: ([Item]) -> String
	let message: LocalizedStringKey
	var button: LocalizedStringKey = "Delete"
	let delete: ([Item]) -> Void

	func body(content: Content) -> some View {
		content
			.alert(items.map(title) ?? "", isPresented: Binding(get: { items != nil }, set: { newValue in
				if !newValue {
					items = nil
				}
			}), presenting: items) { items in
				Button(button, role: .destructive) { delete(items) }
				Button("Cancel", role: .cancel) {}
			} message: { _ in
				Text(message)
			}
	}
}

func copy(_ lines: [String]) {
	NSPasteboard.general.clearContents()
	NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
}

/// Asks for a page to those who run the server, and says what has become of it.
struct PageSysopView: View {
	/// More bytes are refused.
	static let maximumLength = 1000

	let session: Session

	@State private var text = ""
	@State private var isRunning = false
	@State private var failure: String?
	/// What has become of the page, after it was sent.
	@State var delivery: PageDelivery?
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		SheetFrame("Page the Sysop", width: .text) {
			if let delivery {
				Text(delivery.isActive ? "Your page was delivered. The answer comes as a private message." :
					delivery.isStored ? "Nobody may be there at the moment. Those who run the server will see your page as soon as they are back." :
					"Your page was delivered, but nobody may be there at the moment, and the server could not store it.")
					.fixedSize(horizontal: false, vertical: true)
			} else {
				Text("Those who run the server get this message, or see it as soon as they are there.")
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)

				PlainInputField(text: $text, prompt: String(localized: "Message"), height: 120) {
					if !isRunning {
						dismiss()
					}
				}
				.disabled(isRunning)

				ProblemText(isTooLong ? String(localized: "The text is too long.") : failure)
			}
		} buttons: {
			if delivery == nil {
				if isRunning {
					LoadingView()
						.controlSize(.small)
				}

				Button("Cancel", role: .cancel) { dismiss() }
					.keyboardShortcut(.cancelAction)
					.disabled(isRunning)
				Button("Send", action: send)
					.keyboardShortcut(.return, modifiers: .command)
					.buttonStyle(.borderedProminent)
					.disabled(isRunning || isTooLong || !session.canPage || text.allSatisfy(\.isNewline))
			} else {
				Button("Done") { dismiss() }
					.keyboardShortcut(.defaultAction)
			}
		}
		.interactiveDismissDisabled(isRunning)
	}

	private var isTooLong: Bool {
		text.plainText.utf8.count > Self.maximumLength
	}

	private func send() {
		isRunning = true
		failure = nil

		Task {
			do {
				delivery = try await session.page(text)
			} catch {
				failure = StoredPages.explain(error)
			}

			isRunning = false
		}
	}
}

/// Opens the sheet for a page, if the server has pages.
struct PageButton: View {
	let model: AppModel
	/// See `ListedSession`.
	private(set) weak var session: Session?

	var body: some View {
		if session?.canPage == true {
			Button("Page the Sysop…") { session.map { model.sheet = .page($0) } }
		}
	}
}
