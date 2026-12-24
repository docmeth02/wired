import SwiftUI

struct MainView: View {
	let model: AppModel

	var body: some View {
		NavigationSplitView {
			SidebarView(model: model)
				.toolbar(removing: .sidebarToggle)
				.navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
		} detail: {
			StartView(model: model)
		}
		.frame(minWidth: 760, minHeight: 480)
		.modifier(Alerts(model: model))
	}
}

private struct Alerts: ViewModifier {
	@Bindable var model: AppModel

	func body(content: Content) -> some View {
		content
			.alert(model.failure?.title ?? "", isPresented: $model.failure.isPresent(), presenting: model.failure) { _ in
				Button("OK") {}
			} message: { failure in
				Text(failure.message)
			}
			.alert(certificateTitle, isPresented: $model.certificateQuestion.isPresent(),
				presenting: model.certificateQuestion) { question in
				Button("Disconnect", role: .cancel) {}
				Button("Accept New Certificate", role: .destructive) { model.accept(question) }
			} message: { question in
				Text(certificateMessage(for: question.change))
			}
			.dialogSeverity(.critical)
	}

	private var certificateTitle: String {
		guard let change = model.certificateQuestion?.change else { return "" }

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

private extension Binding {
	/// Whether there is a value. Setting this to `false` removes the value.
	func isPresent<Wrapped: Sendable>() -> Binding<Bool> where Value == Wrapped? {
		Binding<Bool>(get: { wrappedValue != nil }, set: { isPresent in
			if !isPresent {
				wrappedValue = nil
			}
		})
	}
}

private extension String {
	/// An alert would add a hyphen where it breaks the line.
	var inTwoLines: String {
		let half = index(startIndex, offsetBy: count / 2)

		return "\(self[..<half])\n\(self[half...])"
	}
}
