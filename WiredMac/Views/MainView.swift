import SwiftUI

struct MainView: View {
	@Bindable var model: AppModel

	@Environment(\.controlActiveState) private var activeState
	@Environment(\.openWindow) private var openWindow

	var body: some View {
		NavigationSplitView {
			SidebarView(model: model)
				.toolbar(removing: .sidebarToggle)
				.navigationSplitViewColumnWidth(min: SidebarView.minimumWidth, ideal: 220, max: 320)
		} detail: {
			if let (session, page) = model.shownSession {
				// Without it, the same page of another server would keep the views of this one.
				SessionView(model: model, session: session, page: page)
					.id(session.id)
			} else if case .tracker(let id) = model.page, let bookmark = model.settings.trackers.first(where: { $0.id == id }) {
				TrackerView(model: model, name: bookmark.name, tracker: model.tracker(for: bookmark))
			} else if model.page == .localServers {
				LocalServersView(model: model, localServers: model.localServers)
			} else if case .bookmark(let id) = model.page, let bookmark = model.availableBookmarks.first(where: { $0.id == id }) {
				BookmarkView(model: model, bookmark: bookmark)
					.id(id)
			} else {
				StartView(model: model)
			}
		}
		.frame(minWidth: 860, minHeight: 480)
		.modifier(LinkOpening())
		.environment(model.formatting)
		.environment(\.replacesEmojiNames, model.settings.replacesEmojiNames)
		.environment(\.openURL, OpenURLAction { url in
			guard url.scheme.flatMap({ ServerAddress.Service(rawValue: $0.lowercased()) }) != nil else { return .systemAction }

			model.open(url)

			return .handled
		})
		.sheet(item: $model.sheet) { SheetView(model: model, sheet: $0) }
		.modifier(Questions(model: model))
		.modifier(Alerts(alerts: model.alerts))
		.onChange(of: activeState, initial: true) { model.isWindowActive = activeState != .inactive }
		.onAppear { model.openWindow = { openWindow(id: "main") } }
		.onDisappear { model.isWindowActive = false }
	}
}

/// Asks before something is lost.
private struct Questions: ViewModifier {
	@Bindable var model: AppModel

	func body(content: Content) -> some View {
		content
			.alert(title, isPresented: isPresented, presenting: model.question) { question in
				switch question {
				case .disconnect(let session):
					// The Return key must not lose what isn't saved or sent.
					Button("Disconnect", role: session.hasUnsavedChanges || session.hasUnsentPictures ? .destructive : nil) { model.close(session) }
				case .clearMessages(let session):
					Button("Clear", role: .destructive) { session.messages.clear() }
				case .clearNews(let session):
					Button("Clear", role: .destructive) { session.clearNews() }
				case .deleteEntry(let entry, let replyCount, let session):
					Button("Delete", role: .destructive) { session.boards.delete(entry, withReplies: replyCount != nil) }
				case .deleteBoard(let board, let session):
					Button("Delete Board", role: .destructive) { session.boards.delete(board) }
				case .delete(let files, let session):
					Button("Delete", role: .destructive) { session.files.delete(files) }
				case .deleteLine(let line, let session):
					Button("Delete", role: .destructive) { session.delete(line) }
				case .remove(let removal):
					Button("Remove", role: .destructive, action: removal.perform)
				case .saveDetails(let unsaved, let session):
					Button("Save") { session.files.save(unsaved) }
						.disabled(!unsaved.canBeSaved || !session.isConnected)
					Button("Don't Save", role: .destructive) {}
				case .removeTransfer(let transfer, let session):
					Button("Remove", role: .destructive) { session.transfers.remove(transfer) }
				}

				Button("Cancel", role: .cancel) {
					if case .saveDetails(let unsaved, _) = question {
						unsaved.details.resume(unsaved)
					}
				}
			} message: { question in
				Text(message(of: question))
			}
	}

	private func message(of question: AppModel.Question) -> String {
		switch question {
		case .disconnect(let session):
			let loss = session.hasUnsavedChanges ?
				String(localized: "The chat, the messages and the changes that are not saved will be lost.") :
				String(localized: "The chat and the messages will be lost.")

			return [loss, AppDelegate.pictureWarning(session.hasUnsentPictures), AppDelegate.transferWarning(session.runningTransferCount)].compactMap { $0 }.joined(separator: " ")

		case .remove(let removal): return removal.message
		case .clearMessages, .clearNews, .delete: return String(localized: "This cannot be undone.")
		case .deleteBoard(let board, _): return String(localized: "All \(board.board.topicCount) topics on it and all replies are lost for everybody. This cannot be undone.")
		case .deleteEntry(_, let replyCount?, _): return String(localized: "\(replyCount) replies are deleted, too. This cannot be undone.")
		case .deleteEntry: return String(localized: "This cannot be undone.")
		case .deleteLine: return String(localized: "Whoever has already received it may still see it.")
		case .saveDetails: return String(localized: "Your changes will be lost if you don't save them.")
		case .removeTransfer: return String(localized: "What was already transferred stays, so that you can continue later.")
		}
	}

	private var title: String {
		switch model.question {
		case .disconnect(let session): String(localized: "Are you sure you want to disconnect from \(session.name)?")
		case .clearMessages: String(localized: "Are you sure you want to clear the messages?")
		case .clearNews: String(localized: "Are you sure you want to clear the news?")
		case .delete(let files, _) where files.count == 1: String(localized: "Are you sure you want to delete “\(files[0].name)”?")
		case .delete(let files, _): String(localized: "Are you sure you want to delete \(files.count) items?")
		case .deleteBoard(let board, _): String(localized: "Are you sure you want to delete the board “\(board.board.name)”?")
		case .deleteEntry(_, .some, _): String(localized: "Are you sure you want to delete the whole topic?")
		case .deleteEntry(let entry, _, let session) where session.boards.isOwn(entry): String(localized: "Are you sure you want to delete your entry?")
		case .deleteEntry(let entry, _, _): String(localized: "Are you sure you want to delete the entry of \(entry.nick)?")
		case .deleteLine(let line, _) where line.isOwn: String(localized: "Are you sure you want to delete your line?")
		case .deleteLine(let line, _):
			line.content.nick.map { String(localized: "Are you sure you want to delete the line of \($0)?") } ??
				String(localized: "Are you sure you want to delete this line?")
		case .remove(let removal): removal.title
		case .saveDetails(let unsaved, _) where unsaved.files.count == 1:
			String(localized: "Do you want to save the changes of “\(unsaved.files[0].name)”?")
		case .saveDetails: String(localized: "Do you want to save the changes of the folders?")
		case .removeTransfer(let transfer, _): String(localized: "Are you sure you want to stop the transfer of “\(transfer.name)”?")
		case nil: ""
		}
	}

	private var isPresented: Binding<Bool> {
		Binding(get: { model.question != nil }, set: { newValue in
			if !newValue {
				model.question = nil
			}
		})
	}
}

private struct Alerts: ViewModifier {
	let alerts: AlertQueue

	func body(content: Content) -> some View {
		content
			.alert(alerts.failure?.title ?? "", isPresented: isPresented(alerts.failure), presenting: alerts.failure) { _ in
				Button("OK") {}
			} message: { failure in
				Text(failure.message)
			}
			.alert(certificateTitle, isPresented: isPresented(alerts.certificateQuestion),
				presenting: alerts.certificateQuestion) { question in
				Button("Disconnect", role: .cancel) {}
				Button("Accept New Certificate", role: .destructive) { question.accept() }
			} message: { question in
				Text(certificateMessage(for: question))
			}
			.dialogSeverity(.critical)
			.alert("You Already Have an Account", isPresented: isPresented(alerts.accountQuestion), presenting: alerts.accountQuestion) { question in
				Button("OK", role: .cancel) {}
				Button("Create Another Account…") { question.create() }
			} message: { question in
				Text(question.message)
			}
	}

	private func isPresented<Value>(_ value: Value?) -> Binding<Bool> {
		let isPresented = value != nil

		return Binding(get: { isPresented }, set: { newValue in
			if isPresented, !newValue {
				alerts.dismiss()
			}
		})
	}

	private var certificateTitle: String {
		guard let change = alerts.certificateQuestion?.change else { return "" }

		return String(localized: "The certificate of \(change.address.fullName) has changed")
	}

	private func certificateMessage(for question: AlertQueue.CertificateQuestion) -> String {
		let change = question.change
		let nothingSent = question.isTracker ? String(localized: "Nothing has been sent.") : String(localized: "Your password has not been sent.")

		let message = String(localized: """
			Someone may be intercepting the connection, or the server has a new certificate. \(nothingSent) \
			Only accept the new certificate if the server's administrator confirms its fingerprint.

			Remembered SHA-256 fingerprint:
			\(change.knownFingerprint.inTwoLines)

			New SHA-256 fingerprint:
			\(change.newFingerprint.inTwoLines)
			""")

		return [message, change.address.ambiguityWarning].compactMap(\.self).joined(separator: "\n\n")
	}
}
