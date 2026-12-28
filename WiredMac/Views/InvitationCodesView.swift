import SwiftUI

/// The invitation codes of a server that can still be used.
struct InvitationCodesView: View {
	let model: AppModel
	let session: Session
	@Bindable var codes: InvitationCodes

	private static var registrationHint: LocalizedStringKey {
		"The server does not accept new accounts. To change this, choose a group in Wired Classic Server, under “Advanced” and “New Accounts”, and do not set “Users can create an account” to “Never”. In wired.conf, set “new accounts group”, and do not set “new accounts” to “off”."
	}

	var body: some View {
		List(codes.canList ? codes.list : [], selection: Binding(in: codes, \.selection, none: [])) { code in
			CodeRow(code: code, secret: codes.secret(of: code))
		}
		.listStyle(.inset)
		.accessibilityLabel("Invitation Codes")
		.focusedOnOpening()
		.overlay { placeholder }
		.safeAreaInset(edge: .bottom, spacing: 0) {
			if codes.obstacle == .registrationIsOff, !codes.list.isEmpty {
				Text(Self.registrationHint)
					.font(.callout)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
					.frame(maxWidth: 560)
					.frame(maxWidth: .infinity)
					.padding(8)
					.background(.bar)
			}
		}
		.contextMenu(forSelectionType: InvitationCode.ID.self) { selection in
			let selected = codes.list.filter { selection.contains($0.id) }

			if !selected.isEmpty {
				copyButton(selected)
				invitationButton(selected)
				Button("Delete…", role: .destructive) { codes.deletion = selected }
					.disabled(!codes.canDelete(selected))
			}
		}
		.onDeleteCommand(perform: codes.canDelete(codes.selectedCodes) ? { codes.deletion = codes.selectedCodes } : nil)
		.onCopyCommand { secrets(of: codes.selectedCodes).isEmpty ? [] : [NSItemProvider(object: secrets(of: codes.selectedCodes).joined(separator: "\n") as NSString)] }
		.navigationSubtitle(codes.canList && !codes.list.isEmpty ? String(localized: "\(codes.list.count) codes") : "")
		.toolbar {
			ToolbarItemGroup {
				Button("Reload", systemImage: "arrow.clockwise") { codes.load() }
					.help("Load the codes again")
					.disabled(!codes.canList)
				Button("Delete Code", systemImage: "trash") { codes.deletion = codes.selectedCodes }
					.help("Delete the selected codes, so that nobody can use them")
					.disabled(!codes.canDelete(codes.selectedCodes))
				copyButton(codes.selectedCodes)
				invitationButton(codes.selectedCodes)
				Button("New Codes…", systemImage: "plus") { model.sheet = .newCodes(session) }
					.labelStyle(.titleAndIcon)
					.help(obstacle)
					.disabled(!codes.canCreate)
			}
		}
		.modifier(DeletionQuestion(items: $codes.deletion, title: { codes in
			codes.count == 1 ? String(localized: "Are you sure you want to delete this code?") :
				String(localized: "Are you sure you want to delete \(codes.count) codes?")
		}, message: "Nobody can use them to create an account any more.", delete: codes.delete))
		// Some may have been used.
		.onAppear(perform: codes.load)
	}

	private var obstacle: String {
		switch codes.obstacle {
		case .missingRight: String(localized: "You may not create codes on this server.")
		case .registrationIsOff: String(localized: "The server does not accept registrations.")
		case nil: ""
		}
	}

	private func secrets(of selected: [InvitationCode]) -> [String] {
		selected.compactMap(codes.secret)
	}

	private func copyButton(_ selected: [InvitationCode]) -> some View {
		Button("Copy", systemImage: "doc.on.doc") { copy(secrets(of: selected)) }
			.help("Copy the codes, as long as they are known")
			.disabled(secrets(of: selected).isEmpty)
	}

	private func invitationButton(_ selected: [InvitationCode]) -> some View {
		Button("Copy Invitation", systemImage: "envelope") { copy([codes.invitations(with: selected)]) }
			.help(codes.hasLocalAddress ? InvitationCodes.addressHint : String(localized: "Copy a text for somebody else, with the code, the address of the server and what to do"))
			.disabled(secrets(of: selected).isEmpty)
	}

	@ViewBuilder
	private var placeholder: some View {
		if !codes.canList {
			if session.isConnected {
				Text("You may not see the invitation codes of this server.")
					.foregroundStyle(.secondary)
			}
		} else if codes.list.isEmpty {
			if codes.isLoading {
				LoadingView()
			} else {
				ContentUnavailableView("No Invitation Codes", systemImage: "ticket", description:
					Text(codes.obstacle == .registrationIsOff ? Self.registrationHint : "With a code, somebody can create an account on this server."))
			}
		}
	}
}

private struct CodeRow: View {
	let code: InvitationCode
	let secret: String?

	var body: some View {
		HStack(alignment: .firstTextBaseline, spacing: 12) {
			VStack(alignment: .leading, spacing: 2) {
				Text(code.note.isEmpty ? String(localized: "No note") : code.note)
					.fontWeight(.semibold)
					.foregroundStyle(code.note.isEmpty ? .secondary : .primary)
				Text("Created by \(code.creator), \(code.created.relativeDescription(in: .middleOfSentence))")
					.font(.callout)
					.foregroundStyle(.secondary)
			}
			.lineLimit(1)

			Spacer(minLength: 0)

			VStack(alignment: .trailing, spacing: 2) {
				if let secret {
					CodeText(code: secret)
				} else {
					Text("Shown only once")
						.foregroundStyle(.secondary)
						.help("The server tells a code only when it is created. If you have lost it, delete it and create another one.")
				}

				Text("Valid until \(code.expires.fullDescription)")
					.font(.callout)
					.foregroundStyle(.secondary)
			}
			.lineLimit(1)
			.fixedSize()
		}
		.padding(.vertical, 5)
		.accessibilityElement(children: .combine)
	}
}

/// A code as people read it.
private struct CodeText: View {
	let code: String

	var body: some View {
		Text(verbatim: InvitationCode.grouped(code))
			.font(.body.monospaced())
			.speechSpellsOutCharacters()
	}
}

/// Asks for what new codes are for, and shows them.
struct NewCodesView: View {
	private enum Validity: Int, CaseIterable {
		case day = 1, week = 7, month = 30, quarter = 90

		/// `nil` for what the server does by itself.
		var duration: Duration? {
			self == .week ? nil : .seconds(rawValue * 24 * 3600)
		}
	}

	let codes: InvitationCodes

	@State private var count = 1
	@State private var validity = Validity.week
	@State private var note = ""
	@State var created: [InvitationCode] = []
	@State private var failure: String?
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		SheetFrame("New Invitation Codes") {
			if created.isEmpty {
				form
			} else {
				result
			}

			ProblemText(failure)
		} buttons: {
			if created.isEmpty {
				if codes.isCreating {
					LoadingView()
						.controlSize(.small)
				}

				Button("Cancel", role: .cancel) { dismiss() }
					.keyboardShortcut(.cancelAction)
					.disabled(codes.isCreating)
				Button("Create", action: create)
					.keyboardShortcut(.defaultAction)
					.disabled(codes.isCreating || !codes.canCreate || isNoteTooLong)
			} else {
				Button(created.count == 1 ? "Copy" : "Copy All") { copy(created.compactMap(\.code)) }
				Button("Copy Invitation") { copy([codes.invitations(with: created)]) }
					.help("Copy a text for somebody else, with the code, the address of the server and what to do")
				Button("Done") { dismiss() }
					.keyboardShortcut(.defaultAction)
			}
		}
		.interactiveDismissDisabled(codes.isCreating)
	}

	private var form: some View {
		Group {
			Text("Each code creates one account, in the group that the administrator of the server has chosen for new accounts.")
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)

			HStack(alignment: .top, spacing: 14) {
				LabeledField("Number") {
					Stepper(value: $count, in: 1...InvitationCodes.maximumNewCodes) {
						Text(count, format: .number)
							.monospacedDigit()
							.frame(minWidth: 24, alignment: .leading)
					}
					.accessibilityLabel("Number")
					.accessibilityValue(Text(count, format: .number))
				}
				.frame(maxWidth: .infinity, alignment: .leading)

				LabeledField("Valid for") {
					Picker("Valid for", selection: $validity) {
						ForEach(Validity.allCases, id: \.self) { validity in
							Text("\(validity.rawValue) days").tag(validity)
						}
					}
					.labelsHidden()
				}
				.frame(maxWidth: .infinity, alignment: .leading)
			}

			LabeledField("Note") {
				TextField("Note", text: $note, prompt: Text("Who the codes are for"))
					.accessibilityLabel("Note")
					.focusedOnOpening()
			}

			ProblemText(isNoteTooLong ? String(localized: "The text is too long.") : nil)
		}
		.disabled(codes.isCreating)
	}

	private var result: some View {
		Group {
			Text("Copy the codes now. The server doesn't show them again.")
				.fixedSize(horizontal: false, vertical: true)

			ScrollView {
				VStack(alignment: .leading, spacing: 6) {
					ForEach(created) { code in
						CodeText(code: code.code ?? "")
							.textSelection(.enabled)
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding(10)
			}
			.scrollBounceBehavior(.basedOnSize)
			.frame(height: min(CGFloat(created.count) * 23 + 20, 220))
			.overlay {
				RoundedRectangle(cornerRadius: 8)
					.strokeBorder(.separator)
			}

			if codes.hasLocalAddress {
				Text(InvitationCodes.addressHint)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
	}

	private var isNoteTooLong: Bool {
		note.plainLine.utf8.count > InvitationCodes.maximumNoteLength
	}

	private func create() {
		failure = nil

		Task {
			let (codes, error) = await codes.create(count: count, validFor: validity.duration, note: note)

			created = codes
			failure = error.map { InvitationCodes.explain($0, isPartial: !codes.isEmpty) }
		}
	}
}
