import SwiftUI

struct MainView: View {
	@Bindable var model: AppModel

	@Environment(\.controlActiveState) private var activeState

	var body: some View {
		NavigationSplitView {
			SidebarView(model: model)
				.toolbar(removing: .sidebarToggle)
				.navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
		} detail: {
			if let (session, page) = model.shownSession {
				SessionView(model: model, session: session, page: page)
			} else {
				StartView(model: model)
			}
		}
		.frame(minWidth: 860, minHeight: 480)
		.environment(\.openURL, OpenURLAction { url in
			guard url.scheme?.lowercased() == "wired" else { return .systemAction }

			model.open(url)

			return .handled
		})
		.sheet(item: $model.sheet, content: SheetView.init)
		.modifier(Questions(model: model))
		.modifier(Alerts(alerts: model.alerts))
		.onChange(of: activeState, initial: true) { model.isWindowActive = activeState != .inactive }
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
					Button("Disconnect") { model.close(session) }
				case .clearMessages(let session):
					Button("Clear", role: .destructive) { session.messages.clear() }
				case .clearNews(let session):
					Button("Clear", role: .destructive) { session.clearNews() }
				case .delete(let files, let session):
					Button("Delete", role: .destructive) { session.files.delete(files) }
				}

				Button("Cancel", role: .cancel) {}
			} message: { question in
				switch question {
				case .disconnect(let session) where session.accounts.hasChanges:
					Text("The chat, the messages and the changes of an account that are not saved will be lost.")
				case .disconnect: Text("The chat and the messages will be lost.")
				case .clearMessages, .clearNews, .delete: Text("This cannot be undone.")
				}
			}
	}

	private var title: String {
		switch model.question {
		case .disconnect(let session): String(localized: "Are you sure you want to disconnect from \(session.name)?")
		case .clearMessages: String(localized: "Are you sure you want to clear the messages?")
		case .clearNews: String(localized: "Are you sure you want to clear the news?")
		case .delete(let files, _) where files.count == 1: String(localized: "Are you sure you want to delete “\(files[0].name)”?")
		case .delete(let files, _): String(localized: "Are you sure you want to delete \(files.count) items?")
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
				Text(certificateMessage(for: question.change))
			}
			.dialogSeverity(.critical)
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

		return String(localized: "The certificate of \(change.address.displayName) has changed")
	}

	private func certificateMessage(for change: CertificateChange) -> String {
		String(localized: """
			Someone may be intercepting the connection, or the server has a new certificate. Your password has not been sent. \
			Only accept the new certificate if the server's administrator confirms its fingerprint.

			Remembered SHA-256 fingerprint:
			\(change.knownFingerprint.inTwoLines)

			New SHA-256 fingerprint:
			\(change.newFingerprint.inTwoLines)
			""")
	}
}
