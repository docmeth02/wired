import SwiftUI

/// Says that what a page shows is not current, and since when.
struct OutdatedNote: View {
	let refresher: Refresher

	var body: some View {
		if refresher.hasFailed {
			ProblemText(refresher.lastSuccess.map { String(localized: "Not current. Last answer of the server: \($0.relativeDescription(in: .middleOfSentence))") }
				?? String(localized: "This could not be loaded."))
				// Or the height that it needs in the narrowest column would enlarge the window.
				.frame(minWidth: 240, maxWidth: .infinity, alignment: .leading)
				.padding(.horizontal, 16)
				.padding(.vertical, 8)
			Divider()
		}
	}
}
