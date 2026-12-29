import SwiftUI

/// The news of a server.
struct NewsView: View {
	let model: AppModel
	let session: Session

	private var news: News { session.news }

	var body: some View {
		ScrollView {
			LazyVStack(alignment: .leading, spacing: 0) {
				ForEach(news.items) { item in
					NewsRow(post: item.post)
					Divider()
				}
			}
			.padding(.horizontal, 24)
			.padding(.vertical, 8)
		}
		.focusable()
		.focusEffectDisabled()
		.focusedOnOpening()
		.accessibilityLabel("News")
		.overlay {
			if news.items.isEmpty {
				if news.isLoading {
					LoadingView()
				} else {
					ContentUnavailableView("No News", systemImage: "newspaper",
						description: session.privileges.postNews ? Text("Choose Post to write the first one.") : nil)
				}
			}
		}
		.background(Color(nsColor: .textBackgroundColor))
		.navigationSubtitle(news.items.isEmpty ? "" : String(localized: "\(news.items.count) posts, newest first"))
		.toolbar {
			ToolbarItemGroup {
				if session.privileges.postNews {
					Button("Post…", systemImage: "square.and.pencil") { model.sheet = .newsPost(session) }
						.labelStyle(.titleAndIcon)
						.disabled(!session.isConnected)
				}

				Menu("More", systemImage: "ellipsis") {
					Button("Reload") { session.loadNews() }

					if session.privileges.clearNews {
						ClearNewsButton(model: model, session: session)
					}
				}
				.menuIndicator(.hidden)
				.accessibilityLabel("More")
				.disabled(!session.isConnected)
			}
		}
	}
}

struct ClearNewsButton: View {
	let model: AppModel
	let session: Session?

	var body: some View {
		Button("Clear News…", role: .destructive) { model.question = session.map(AppModel.Question.clearNews) }
			.disabled(session?.isConnected != true || session?.privileges.clearNews != true)
	}
}

private struct NewsRow: View {
	let post: NewsPost

	var body: some View {
		HStack(alignment: .top, spacing: 14) {
			AvatarView(nick: post.nick, size: 32)

			VStack(alignment: .leading, spacing: 4) {
				HStack(alignment: .firstTextBaseline, spacing: 7) {
					Text(post.nick)
						.font(.system(size: 15, weight: .semibold))
						.foregroundStyle(Color(nsColor: Avatar.textColor(of: post.nick)))
					Text(post.date?.relativeDescription ?? "")
						.font(.callout)
						.foregroundStyle(.secondary)
				}

				LinkedText(text: FormattedText(post.text))
					.chatText()
			}
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.padding(.vertical, 18)
		.accessibilityElement(children: .contain)
	}
}
