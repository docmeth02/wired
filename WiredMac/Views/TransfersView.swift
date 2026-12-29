import SwiftUI

/// The downloads and uploads of a server.
struct TransfersView: View {
	let model: AppModel
	let session: Session

	private var transfers: Transfers { session.transfers }

	var body: some View {
		List(selection: Binding(in: transfers, \.selection, none: nil)) {
			let unfinished = transfers.unfinished
			let finished = transfers.transfers.filter { $0.state == .finished }

			if !unfinished.isEmpty {
				Section("In Progress") {
					ForEach(unfinished) { transfer in
						UnfinishedRow(transfer: transfer, transfers: transfers) { model.remove(transfer, of: session) }
							.typeSelectEquivalent(Text(transfer.name))
					}
					.onMove(perform: transfers.move)
				}
			}

			if !finished.isEmpty {
				Section("Finished") {
					ForEach(finished) { transfer in
						FinishedRow(transfer: transfer)
							.typeSelectEquivalent(Text(transfer.name))
					}
				}
			}
		}
		.listStyle(.inset)
		.accessibilityLabel("Transfers")
		.contextMenu(forSelectionType: Transfer.ID.self) { identifiers in
			if let transfer = transfers.transfers.first(where: { identifiers.contains($0.id) }) {
				TransferActions(model: model, session: session, transfer: transfer)
			}
		} primaryAction: { identifiers in
			if let transfer = transfers.transfers.first(where: { identifiers.contains($0.id) }) {
				open(transfer)
			}
		}
		.onDeleteCommand { transfers.selected.map { model.remove($0, of: session) } }
		.focusedOnOpening()
		.overlay {
			if transfers.transfers.isEmpty {
				ContentUnavailableView("No Transfers", systemImage: "arrow.up.arrow.down",
					description: Text("Downloads and uploads of this server appear here."))
			}
		}
		.navigationSubtitle(transfers.summary)
		.toolbar {
			ToolbarItem {
				Button("Clear Finished") { transfers.removeFinished() }
					.disabled(!transfers.transfers.contains { $0.state == .finished })
			}
		}
	}

	/// Starts what waits, or shows what has come.
	private func open(_ transfer: Transfer) {
		if transfer.canStart, session.isConnected {
			transfers.start(transfer)
		} else if transfer.state == .finished {
			transfer.showInFinder()
		}
	}
}

/// What can be done with a transfer, for menus.
struct TransferActions: View {
	let model: AppModel
	let session: Session
	let transfer: Transfer

	private var transfers: Transfers { session.transfers }

	var body: some View {
		if transfer.canPause {
			Button("Pause") { transfers.pause(transfer) }
		} else if transfer.canStart {
			Button(transfer.startTitle) { transfers.start(transfer) }
				.disabled(!session.isConnected)
		}

		if transfer.localURL != nil {
			Button("Show in Finder", action: transfer.showInFinder)
		}

		Button("Show in Files") { FileActions(model: model, session: session).showInFiles(transfer.remotePath) }
		Divider()
		Button("Remove", role: .destructive) { model.remove(transfer, of: session) }
	}
}

private struct UnfinishedRow: View {
	let transfer: Transfer
	let transfers: Transfers
	let remove: () -> Void

	var body: some View {
		HStack(spacing: 12) {
			TransferIcon(transfer: transfer)

			VStack(alignment: .leading, spacing: 3) {
				TransferName(transfer: transfer)

				if transfer.state != .queued {
					ProgressView(value: transfer.fraction ?? 0)
						.accessibilityLabel(transfer.name)
				}

				Text(transfer.statusDescription)
					.font(.callout)
					.monospacedDigit()
					.foregroundStyle(.secondary)

				if let failure = transfer.failure {
					Label {
						Text(failure)
					} icon: {
						Image(systemName: "exclamationmark.triangle.fill")
							.foregroundStyle(.orange)
							.accessibilityLabel("Error")
					}
					.font(.callout)
				}
			}
			.frame(maxWidth: .infinity, alignment: .leading)

			Group {
				if transfer.canPause {
					Button("Pause", systemImage: "pause") { transfers.pause(transfer) }
						.help("Pause")
				} else if transfer.canStart {
					Button(transfer.startTitle, systemImage: "play") { transfers.start(transfer) }
						.help(transfer.startTitle)
				}

				Button("Remove", systemImage: "xmark", action: remove)
					.help("Remove")
			}
			.labelStyle(.iconOnly)
			.buttonStyle(.borderless)
		}
		.padding(.vertical, 8)
		.accessibilityElement(children: .contain)
	}
}

private struct FinishedRow: View {
	let transfer: Transfer

	var body: some View {
		HStack(spacing: 12) {
			TransferIcon(transfer: transfer)

			VStack(alignment: .leading, spacing: 3) {
				TransferName(transfer: transfer)
				Text(transfer.statusDescription)
					.font(.callout)
					.foregroundStyle(.secondary)
			}

			Spacer()

			if transfer.localURL != nil {
				Button("Show in Finder", action: transfer.showInFinder)
			}
		}
		.padding(.vertical, 8)
		.accessibilityElement(children: .contain)
	}
}

private struct TransferName: View {
	let transfer: Transfer

	var body: some View {
		HStack(spacing: 6) {
			Text(transfer.name)
				.fontWeight(.semibold)
				.lineLimit(1)
				.truncationMode(.middle)
				.help(transfer.remotePath.printableLine)

			// There are no transfers without encryption, but this one may not have a connection yet.
			if transfer.state == .running || transfer.state == .finished {
				Image(systemName: "lock")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
					.help("Encrypted")
					.accessibilityLabel("Encrypted")
			}
		}
	}
}

/// The icon of the file, with the direction in a corner.
private struct TransferIcon: View {
	let transfer: Transfer

	var body: some View {
		FileIcon(.icon(for: transfer.isFolder ? .folder : .file, path: transfer.remotePath), size: 32)
			.overlay(alignment: .bottomTrailing) {
				DirectionImage(transfer: transfer)
					.background(Color(nsColor: .textBackgroundColor), in: .circle)
					.offset(x: 4, y: 2)
			}
	}
}

private struct DirectionImage: View {
	let transfer: Transfer

	var body: some View {
		Image(systemName: transfer.direction == .download ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
			.foregroundStyle(transfer.state == .running ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
			.accessibilityLabel(transfer.direction == .download ? "Download" : "Upload")
	}
}

/// The current transfer, at the bottom of the other pages.
struct TransferStrip: View {
	let transfer: Transfer
	let queuedCount: Int
	let show: () -> Void

	var body: some View {
		Button(action: show) {
			HStack(spacing: 12) {
				DirectionImage(transfer: transfer)
				Text(transfer.name)
					.fontWeight(.semibold)
					.lineLimit(1)
					.truncationMode(.middle)
					.frame(maxWidth: 240, alignment: .leading)
					.fixedSize(horizontal: true, vertical: false)
				ProgressView(value: transfer.fraction ?? 0)
				Text(status)
					.monospacedDigit()
					.foregroundStyle(.secondary)
					.lineLimit(1)
					.layoutPriority(1)
			}
			.font(.callout)
			.padding(.horizontal, 16)
			.frame(height: 34)
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.help("Show the transfers")
		.accessibilityElement(children: .combine)
	}

	private var status: String {
		queuedCount > 0 ? "\(transfer.statusDescription) · \(String(localized: "\(queuedCount) queued"))" : transfer.statusDescription
	}
}

extension Transfers {
	/// "1 running, 1 queued, 2 finished"
	var summary: String {
		let runningCount = transfers.count { $0.isActive && !$0.isQueued }
		let stoppedCount = transfers.count { [.paused, .stopped, .disconnected].contains($0.state) }
		let finishedCount = transfers.count { $0.state == .finished }

		return [
			runningCount > 0 ? String(localized: "\(runningCount) running") : nil,
			queuedCount > 0 ? String(localized: "\(queuedCount) queued") : nil,
			stoppedCount > 0 ? String(localized: "\(stoppedCount) stopped") : nil,
			finishedCount > 0 ? String(localized: "\(finishedCount) finished") : nil,
		].compactMap { $0 }.joinedPhrases
	}

	var queuedCount: Int {
		transfers.count(where: \.isQueued)
	}

	/// The one that says most about what is going on.
	var currentTransfer: Transfer? {
		transfers.first { $0.state == .running } ?? transfers.first(where: \.isActive)
	}
}

extension Transfer {
	fileprivate var isQueued: Bool {
		if case .queuedByServer = state { true } else { state == .queued }
	}

	fileprivate var startTitle: LocalizedStringKey {
		state == .queued ? "Start Now" : "Continue"
	}

	/// The file on this computer, as far as there is one.
	fileprivate var localURL: URL? {
		url.flatMap { $0.kind == nil ? nil : $0 }
	}

	fileprivate func showInFinder() {
		if let localURL {
			NSWorkspace.shared.activateFileViewerSelecting([localURL])
		}
	}

	/// "2.7 of 39.1 MB · 391.2 KB/s · 1:35 left"
	var statusDescription: String {
		switch state {
		case .queued:
			String(localized: "Queued")
		case .listing:
			fileCount == 0 ? String(localized: "Listing the folder…") : String(localized: "Listing the folder… \(fileCount) files")
		case .requested:
			String(localized: "Waiting for the server…")
		case .queuedByServer(let position):
			String(localized: "Queued by the server at position \(Int(position))")
		case .running:
			[progressDescription, speed.speedDescription, remainingTime.map { String(localized: "\($0.clockDescription) left") }]
				.compactMap { $0 }.joined(separator: " · ")
		case .recovering:
			String(localized: "Connection Lost · \(progressDescription)")
		case .paused:
			String(localized: "Paused · \(progressDescription)")
		case .stopped:
			String(localized: "Stopped · \(progressDescription)")
		case .disconnected:
			String(localized: "Interrupted · \(progressDescription)")
		case .finished:
			finalDescription
		}
	}

	private var progressDescription: String {
		let size = size.byteDescription
		var transferred = transferred.byteDescription

		// "2.7 of 39.1 MB" for the same unit.
		if let unit = size.split(whereSeparator: \.isWhitespace).last, transferred.hasSuffix(unit) {
			transferred = transferred.dropLast(unit.count).trimmingCharacters(in: .whitespaces)
		}

		let bytes = String(localized: "\(transferred) of \(size)")

		return isFolder ? String(localized: "\(finishedFileCount) of \(fileCountDescription) · \(bytes)") : bytes
	}

	private var fileCountDescription: String {
		String(localized: "\(fileCount) files")
	}

	private var finalDescription: String {
		var parts = [size.byteDescription]

		if isFolder {
			parts.insert(fileCountDescription, at: 0)
		}

		if duration >= 1 {
			parts.append(String(localized: "\(averageSpeed.speedDescription), took \(duration.clockDescription)"))
		}

		if skippedFileCount > 0 {
			parts.append(String(localized: "\(skippedFileCount) with unusable names left out"))
		}

		if unconfirmedFileCount > 0 {
			parts.append(isFolder ? String(localized: "\(unconfirmedFileCount) sent but not visible, as usual in a drop box") :
				String(localized: "sent but not visible, as usual in a drop box"))
		}

		return parts.joined(separator: " · ")
	}
}

private extension TimeInterval {
	/// "1:35" or "2:01:35"
	var clockDescription: String {
		let duration = Duration.seconds(Swift.min(self, 99 * 3600).rounded())

		return duration.formatted(.time(pattern: duration < .seconds(3600) ? .minuteSecond : .hourMinuteSecond))
	}
}
