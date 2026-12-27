import SwiftUI

/// Who wants an account on a server, with what they say about themselves.
struct ApplicationsView: View {
	let model: AppModel
	let session: Session
	@Bindable var applications: Applications

	var body: some View {
		List(applications.canList ? applications.list : [], selection: Binding(in: applications, \.selection, none: [])) { application in
			ApplicationRow(application: application)
				.typeSelectEquivalent(Text(verbatim: application.login))
		}
		.listStyle(.inset)
		.accessibilityLabel("Applications")
		.focusedOnOpening()
		.overlay { placeholder }
		.contextMenu(forSelectionType: AccountApplication.ID.self) { selection in
			let selected = applications.list.filter { selection.contains($0.id) }

			if !selected.isEmpty {
				Button("Accept") { applications.decide(selected, isApproved: true) }
				Button("Decline…", role: .destructive) { applications.refusal = selected }
				Divider()
				Button("Copy") { copy(selected.map(\.text)) }
			}
		}
		.onDeleteCommand(perform: canDecide ? { applications.refusal = applications.selected } : nil)
		.navigationSubtitle(applications.canList && !applications.list.isEmpty ? String(localized: "\(applications.list.count) applications") : "")
		.toolbar {
			ToolbarItemGroup {
				Button("Reload", systemImage: "arrow.clockwise") { applications.load() }
					.help("Load the list again")
					.disabled(!applications.canList)
				Button("Decline…", systemImage: "xmark") { applications.refusal = applications.selected }
					.labelStyle(.titleAndIcon)
					.help("Decline the selected applications")
					.disabled(!canDecide)
				Button("Accept", systemImage: "checkmark") { applications.decide(applications.selected, isApproved: true) }
					.labelStyle(.titleAndIcon)
					.help("Create the accounts of the selected applications")
					.disabled(!canDecide)
			}
		}
		.modifier(DeletionQuestion(items: $applications.refusal, title: { applications in
			applications.count == 1 ? String(localized: "Are you sure you want to decline the application of \(applications[0].login)?") :
				String(localized: "Are you sure you want to decline \(applications.count) applications?")
		}, message: "They can apply again.", button: "Decline Application", delete: { [weak applications] in applications?.decide($0, isApproved: false) }))
		// Others may have decided about some.
		.onAppear(perform: applications.load)
	}

	private var canDecide: Bool {
		applications.canList && !applications.selected.isEmpty
	}

	@ViewBuilder
	private var placeholder: some View {
		if !applications.canList {
			if session.isConnected {
				Text("You may not decide about accounts on this server.")
					.foregroundStyle(.secondary)
			}
		} else if applications.list.isEmpty {
			if applications.isLoading {
				LoadingView()
			} else {
				ContentUnavailableView("No Applications", systemImage: "person.badge.clock", description: Text("Whoever wants an account waits here until you decide."))
			}
		}
	}
}

private struct ApplicationRow: View {
	let application: AccountApplication

	var body: some View {
		HStack(alignment: .top, spacing: 12) {
			AvatarView(nick: application.login, size: 32)

			VStack(alignment: .leading, spacing: 3) {
				HStack(alignment: .firstTextBaseline, spacing: 7) {
					Text(application.login)
						.fontWeight(.semibold)

					if let address = application.address {
						Text(address)
							.font(.callout)
							.foregroundStyle(.secondary)
							.textSelection(.enabled)
					}

					Spacer(minLength: 0)
					Text(application.date.relativeDescription)
						.font(.callout)
						.foregroundStyle(.secondary)
						.fixedSize()
				}
				.lineLimit(1)

				if application.text.isEmpty {
					Text("No text")
						.foregroundStyle(.secondary)
				} else {
					LongText(application.text)
				}
			}
		}
		.padding(.vertical, 6)
		.accessibilityElement(children: .combine)
	}
}

/// The beginning of a text that a stranger has written, and the rest if the user wants to read it.
private struct LongText: View {
	private static let lineLimit = 5

	let text: String

	@State private var shownHeight: CGFloat = 0
	@State private var fullHeight: CGFloat = 0
	@State private var isExpanded = false

	init(_ text: String) {
		self.text = text
	}

	var body: some View {
		Text(text)
			.lineLimit(isExpanded ? nil : Self.lineLimit)
			.fixedSize(horizontal: false, vertical: true)
			.onGeometryChange(for: CGFloat.self, of: \.size.height) { shownHeight = $0 }
			.background(alignment: .top) {
				Text(text)
					.fixedSize(horizontal: false, vertical: true)
					.onGeometryChange(for: CGFloat.self, of: \.size.height) { fullHeight = $0 }
					.hidden()
					.accessibilityHidden(true)
			}

		if isExpanded || fullHeight > shownHeight + 1 {
			Button(isExpanded ? "Show Less" : "Show All") { isExpanded.toggle() }
				.buttonStyle(.link)
				.font(.callout)
		}
	}
}

/// Says that somebody has to approve the account, and what is possible until then.
struct WaitingView: View {
	let model: AppModel
	let applicant: AppModel.Applicant

	@Environment(\.dismiss) private var dismiss

	var body: some View {
		SheetFrame(applicant.isNew ? "Your Application Was Sent" : "Your Application Is Waiting") {
			HStack(alignment: .top, spacing: 14) {
				Image(systemName: "person.badge.clock")
					.font(.system(size: 30))
					.foregroundStyle(.secondary)
					.accessibilityHidden(true)

				Text("Somebody who runs “\(applicant.address.displayName)” has to approve the account “\(applicant.login)”. After that, you can log in with it and your password.")
					.fixedSize(horizontal: false, vertical: true)
			}

			if !applicant.isGuest {
				Text("Until then, you can come in as a guest if the server has guests.")
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
		} buttons: {
			if !applicant.isGuest {
				Button("Come In as Guest") { model.connectAsGuest(insteadOf: applicant) }
			}

			Button("OK") { dismiss() }
				.keyboardShortcut(.defaultAction)
		}
	}
}
