import SwiftUI

/// The emoji that are at hand. All others are in the picker of the system.
enum CommonEmoji {
	static let all = ["👍", "❤️", "😂", "🎉", "😮", "😢"]

	/// Those with what others have added to an entry, so that everything can be added and taken back with the keyboard.
	static func all(with reactions: [Reaction]) -> [String] {
		all + reactions.map(\.emoji).filter { !all.contains($0) }
	}
}

extension Reaction {
	/// What VoiceOver says, and the menu.
	var label: String {
		([emoji, String(localized: "\(count) users")] + (isOwn ? [String(localized: "including you")] : [])).joined(separator: ", ")
	}
}

/// Who has reacted to an entry, and emoji to add.
struct ReactionPanel: View {
	let session: Session
	let number: EntryID
	/// Whether the panel is only a hint, so that nothing in it can be used.
	var isHint = false
	/// Closes the panel, and opens the picker of the system if the user wants another emoji.
	let close: (_ wantsMore: Bool) -> Void

	@State private var reactors: [Reactors]?
	@State private var problem: String?

	var body: some View {
		let reactions = session.reactions(to: number)

		VStack(alignment: .leading, spacing: 10) {
			if !isHint, session.canReact(to: number) {
				HStack(spacing: 4) {
					ForEach(CommonEmoji.all, id: \.self) { emoji in
						button(emoji, reactions.first { $0.emoji == emoji })
					}

					Button("More Emoji…", systemImage: "face.smiling") { close(true) }
						.labelStyle(.iconOnly)
						.buttonStyle(.borderless)
						.font(.system(size: 17))
						.frame(width: 32, height: 32)
						.help("More Emoji…")
						.disabled(!session.hasRoomForReaction(to: number))
				}
			}

			if !reactions.isEmpty {
				names(reactions)
			} else if isHint || !session.canReact(to: number) {
				Text("No Reactions")
					.foregroundStyle(.secondary)
			}

			if let problem {
				Text(problem)
					.font(.callout)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
		.padding(12)
		.frame(minWidth: 150, maxWidth: 290, alignment: .leading)
		.fixedSize(horizontal: true, vertical: true)
		.task(id: reactions) { await load(reactions) }
	}

	private func button(_ emoji: String, _ reaction: Reaction?) -> some View {
		Button {
			session.react(with: emoji, to: number)
			close(false)
		} label: {
			Text(emoji)
				.font(.system(size: 19))
				.frame(width: 32, height: 32)
				.background(reaction?.isOwn == true ? Color.accentColor.opacity(0.2) : .clear, in: .rect(cornerRadius: 7))
				.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.disabled(reaction == nil && !session.hasRoomForReaction(to: number))
		.accessibilityLabel(reaction?.label ?? emoji)
		.accessibilityAddTraits(reaction?.isOwn == true ? .isSelected : [])
	}

	private func names(_ reactions: [Reaction]) -> some View {
		Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
			ForEach(reactions, id: \.emoji) { reaction in
				GridRow {
					Text(reaction.emoji)
					Text(description(of: reaction))
						.lineLimit(4)
						.frame(maxWidth: 230, alignment: .leading)
						.fixedSize(horizontal: false, vertical: true)
				}
				.accessibilityElement(children: .combine)
			}
		}
		.font(.callout)
	}

	/// The names as soon as they are known, and before that how many there are.
	private func description(of reaction: Reaction) -> String {
		let nicks = reactors?.first { $0.emoji == reaction.emoji }?.nicks ?? []
		let others = reaction.count - nicks.count

		return nicks.isEmpty ? String(localized: "\(reaction.count) users") :
			(nicks + (others > 0 ? [String(localized: "\(others) more")] : [])).formatted(.list(type: .and))
	}

	private func load(_ reactions: [Reaction]) async {
		guard !reactions.isEmpty, session.hasReactions else { return }

		do {
			reactors = try await session.reactors(of: number)
			problem = nil
		} catch let error as ServerError {
			problem = error.fullDescription
		} catch {
			// The panel is closed, or the connection is lost, which is shown elsewhere.
		}
	}
}

/// The reactions below an entry of a board.
struct ReactionChips: View {
	let session: Session
	let entry: StoredEntry
	@Binding var isPanelShown: Bool

	/// The emoji under the pointer after a while.
	@State private var hoveredEmoji: String?
	@State private var isHintShown = false

	var body: some View {
		FlowLayout(spacing: 6) {
			ForEach(entry.reactions, id: \.emoji, content: chip)
		}
		.onHover { isInside in
			if !isInside {
				(hoveredEmoji, isHintShown) = (nil, false)
			}
		}
		.task(id: hoveredEmoji) {
			if hoveredEmoji != nil, !isPanelShown, (try? await Task.sleep(for: ReactionPopover.delay)) != nil {
				isHintShown = true
			}
		}
		.popover(isPresented: $isHintShown, arrowEdge: .bottom) {
			ReactionPanel(session: session, number: entry.id, isHint: true) { _ in }
		}
	}

	private func chip(_ reaction: Reaction) -> some View {
		Button {
			isHintShown = false

			if session.canReact(to: entry.id) {
				session.react(with: reaction.emoji, to: entry.id)
			} else {
				isPanelShown = true
			}
		} label: {
			HStack(spacing: 5) {
				Text(reaction.emoji)
				Text(reaction.count.formatted())
					.monospacedDigit()
					.foregroundStyle(reaction.isOwn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
			}
			.font(.callout)
			.padding(.horizontal, 8)
			.padding(.vertical, 3)
			.background(reaction.isOwn ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.6)), in: .capsule)
			.contentShape(.capsule)
		}
		.buttonStyle(.plain)
		.onHover { isInside in
			if isInside {
				hoveredEmoji = reaction.emoji
			}
		}
		.accessibilityLabel(reaction.label)
		.accessibilityAddTraits(reaction.isOwn ? .isSelected : [])
	}
}

/// Puts views in lines like words.
struct FlowLayout: Layout {
	var spacing: CGFloat

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		places(in: proposal.width ?? .infinity, subviews).size
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		for (subview, origin) in zip(subviews, places(in: bounds.width, subviews).origins) {
			subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
		}
	}

	private func places(in width: CGFloat, _ subviews: Subviews) -> (origins: [CGPoint], size: CGSize) {
		var (origins, size, x, y, height): ([CGPoint], CGSize, CGFloat, CGFloat, CGFloat) = ([], .zero, 0, 0, 0)

		for subview in subviews {
			let subviewSize = subview.sizeThatFits(.unspecified)

			if x > 0, x + subviewSize.width > width {
				(x, y, height) = (0, y + height + spacing, 0)
			}

			origins.append(CGPoint(x: x, y: y))
			x += subviewSize.width + spacing
			height = max(height, subviewSize.height)
			size = CGSize(width: max(size.width, x - spacing), height: y + height)
		}

		return (origins, size)
	}
}

/// Shows the panel for the reactions beside a line of the chat.
@MainActor
final class ReactionPopover: NSObject, NSPopoverDelegate {
	/// How long the pointer has to rest on a reaction until its names are shown.
	static let delay = Duration.milliseconds(600)

	private var popover: NSPopover?
	private(set) var isHint = false

	/// `content` makes the view, and gets what closes it.
	func show(at area: NSRect, in view: NSView, isHint: Bool = false, content: (@escaping (_ wantsMore: Bool) -> Void) -> AnyView, more: @escaping () -> Void = {}) {
		close()

		let popover = NSPopover()

		self.isHint = isHint
		popover.behavior = isHint ? .semitransient : .transient
		popover.delegate = self
		popover.contentViewController = NSHostingController(rootView: content { [weak self] wantsMore in
			self?.close()

			if wantsMore {
				more()
			}
		})
		popover.show(relativeTo: area, of: view, preferredEdge: .maxY)
		self.popover = popover
	}

	var isShown: Bool { popover?.isShown == true }

	func close() {
		popover?.close()
		popover = nil
	}

	/// The user can also close it with a click elsewhere. The view in it holds the session.
	func popoverDidClose(_ notification: Notification) {
		if notification.object as? NSPopover === popover {
			popover = nil
		}
	}
}

/// Takes the emoji that the user chooses in the picker of the system, which types it into the view with the focus.
final class EmojiCatcher: NSTextView {
	private var receive: ((String) -> Void)?
	private weak var previousResponder: NSResponder?

	/// Opens the picker beside an area.
	static func pick(in view: NSView, at area: NSRect, _ receive: @escaping (String) -> Void) {
		if catchEmoji(in: view, at: area, receive) != nil {
			NSApp.orderFrontCharacterPalette(nil)
		}
	}

	/// Without the picker, the user can also type an emoji.
	static func catchEmoji(in view: NSView, at area: NSRect, _ receive: @escaping (String) -> Void) -> EmojiCatcher? {
		guard let window = view.window else { return nil }

		let catcher = EmojiCatcher(frame: NSRect(x: area.minX, y: area.minY, width: 1, height: max(area.height, 16)))

		catcher.drawsBackground = false
		catcher.insertionPointColor = .clear
		catcher.receive = receive
		catcher.previousResponder = window.firstResponder
		catcher.setAccessibilityLabel(String(localized: "Choose an emoji"))
		view.addSubview(catcher)
		window.makeFirstResponder(catcher)

		return catcher
	}

	override func insertText(_ string: Any, replacementRange: NSRange) {
		let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
		let receive = receive

		end()

		if Reaction.isValid(text) {
			receive?(text)
		} else {
			NSSound.beep()
		}
	}

	override func doCommand(by selector: Selector) {
		end()
	}

	override func resignFirstResponder() -> Bool {
		let result = super.resignFirstResponder()

		if result, receive != nil {
			receive = nil
			// The window is still changing its first responder.
			Task { removeFromSuperview() }
		}

		return result
	}

	private func end() {
		guard receive != nil else { return }

		receive = nil
		window?.makeFirstResponder(previousResponder)
		removeFromSuperview()
	}
}
