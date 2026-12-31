import SwiftUI

struct MainView: View {
	let model: ServerModel

	var body: some View {
		NavigationSplitView {
			PageList(model: model)
				.toolbar(removing: .sidebarToggle)
			.navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 280)
		} detail: {
			page
				.navigationTitle(Text(model.page.title))
		}
		.frame(minWidth: 720, minHeight: 480)
		.sheet(isPresented: .constant(model.progress != nil)) {
			ProgressSheet(message: model.progress ?? "", operation: model.operation)
		}
	}

	@ViewBuilder
	private var page: some View {
		switch model.page {
		case .overview: OverviewView(model: model)
		case .accounts: AccountsView(model: model, accounts: model.accounts)
		case .general: GeneralPage(model: model, config: model.config)
		case .advanced: AdvancedPage(config: model.config, accounts: model.accounts)
		case .system: SystemPage(model: model, config: model.config)
		case .log: LogView(log: model.log)
		}
	}
}

/// The pages in the sidebar.
struct PageList: View {
	let model: ServerModel

	var body: some View {
		// Saving may show a dialog, which must not happen while the list changes its selection.
		List(selection: Binding(get: { model.page }, set: { page in
			if let page {
				Task { model.show(page) }
			}
		})) {
			row(.overview)
			row(.accounts)

			Section("Settings") {
				row(.general)
				row(.advanced)
				row(.system)
			}

			row(.log)
		}
		.listStyle(.sidebar)
	}

	private func row(_ page: ServerModel.Page) -> some View {
		Label {
			Text(page.title)
		} icon: {
			Image(systemName: page.symbolName)
				.accessibilityHidden(true)
		}
		.tag(page)
	}
}

struct ProgressSheet: View {
	let message: String
	var operation: Progress?

	var body: some View {
		Group {
			if let operation {
				// It is changed by another thread, many times in a second.
				TimelineView(.periodic(from: .now, by: 0.2)) { _ in
					bar(for: operation)
				}
			} else {
				HStack(spacing: 12) {
					ProgressView()
						.controlSize(.small)
						.accessibilityLabel(message)
					Text(message)
				}
			}
		}
		.padding(20)
		.frame(minWidth: 300, alignment: .leading)
		.interactiveDismissDisabled()
	}

	private func bar(for operation: Progress) -> some View {
		VStack(alignment: .leading, spacing: 12) {
			// Without the number, it is not known yet how much there is to do.
			ProgressView(value: operation.totalUnitCount > 0 ? min(operation.fractionCompleted, 1) : nil) {
				Text(message)
			}
			.progressViewStyle(.linear)
			.frame(width: 320)

			HStack {
				Spacer()
				Button("Cancel", role: .cancel) { operation.cancel() }
					.keyboardShortcut(.cancelAction)
					.disabled(!operation.isCancellable || operation.isCancelled)
			}
		}
	}
}

extension ServerModel.Page {
	var title: LocalizedStringResource {
		switch self {
		case .overview: "Overview"
		case .accounts: "Accounts"
		case .general: "General"
		case .advanced: "Advanced"
		case .system: "System"
		case .log: "Log"
		}
	}

	var symbolName: String {
		switch self {
		case .overview: "gauge.with.dots.needle.50percent"
		case .accounts: "person.2"
		case .general: "gearshape"
		case .advanced: "slider.horizontal.3"
		case .system: "desktopcomputer"
		case .log: "doc.text"
		}
	}
}
