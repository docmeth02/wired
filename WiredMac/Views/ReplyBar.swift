import SwiftUI

/// Says above a field what its text answers.
struct ReplyBar: View {
	let title: String
	let text: String
	let help: LocalizedStringKey
	let cancel: () -> Void

	var body: some View {
		HStack(spacing: 6) {
			Label {
				Text(title)
					.fontWeight(.semibold)
				+ Text(verbatim: text.isEmpty ? "" : "  " + text)
					.foregroundStyle(.secondary)
			} icon: {
				Image(systemName: "arrowshape.turn.up.left")
			}
			.lineLimit(1)

			Spacer(minLength: 0)

			Button("Cancel", systemImage: "xmark.circle.fill", action: cancel)
				.labelStyle(.iconOnly)
				.buttonStyle(.plain)
				.foregroundStyle(.secondary)
				.help(help)
		}
		.padding(.horizontal, 16)
		.padding(.top, 10)
	}
}
