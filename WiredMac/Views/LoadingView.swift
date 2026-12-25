import SwiftUI

/// Shows that something is being loaded.
struct LoadingView: View {
	var body: some View {
		ProgressView()
			.accessibilityLabel("Loading…")
	}
}
