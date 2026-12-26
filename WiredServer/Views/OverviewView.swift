import Charts
import SwiftUI

/// Whether the server runs, what it does at the moment and what can be done with it.
struct OverviewView: View {
	let model: ServerModel

	private var status: StatusModel { model.status }

	var body: some View {
		Form {
			Section {
				HStack(spacing: 14) {
					Image(nsImage: NSApplication.shared.applicationIconImage)
						.resizable()
						.frame(width: 48, height: 48)
						.accessibilityHidden(true)

					VStack(alignment: .leading, spacing: 2) {
						Text(status.text)
							.font(.headline)
						Text(status.version)
							.font(.callout)
							.foregroundStyle(.secondary)
					}
					.fixedSize(horizontal: false, vertical: true)
					.textSelection(.enabled)
				}

				// One row if it has room for all buttons in the language of the user.
				ViewThatFits(in: .horizontal) {
					HStack {
						startAndRestart
						Spacer()
						actions
					}

					VStack(alignment: .leading) {
						HStack { startAndRestart }

						ViewThatFits(in: .horizontal) {
							HStack { actions }
							VStack(alignment: .leading) { actions }
						}
					}
				}
			}

			Section("Users and Transfers") {
				amount("Current users", status.traffic.users.formatted())
				amount("Current downloads", status.traffic.downloads.formatted())
				amount("Current uploads", status.traffic.uploads.formatted())
			}

			Section("Traffic") {
				amount("Data in", StatusModel.size(status.traffic.bytesIn))
				amount("Data out", StatusModel.size(status.traffic.bytesOut))
				amount("Data in per second", "\(StatusModel.size(status.traffic.speedIn))/s")
				amount("Data out per second", "\(StatusModel.size(status.traffic.speedOut))/s")
				TrafficGraph(speedsIn: status.speedsIn, speedsOut: status.speedsOut)
			}
		}
		.formStyle(.grouped)
	}

	@ViewBuilder
	private var startAndRestart: some View {
		Button(status.isRunning ? "Stop" : "Start") { model.startOrStop() }
			.disabled(!model.canStartOrStop)
			.fixedSize()
		Button("Restart") { model.restart() }
			.disabled(!model.canControl)
			.fixedSize()
	}

	@ViewBuilder
	private var actions: some View {
		Group {
			Button("Reload Configuration") { model.reloadConfiguration() }
			Button("Index Files") { model.indexFiles() }
			Button("Register With Trackers") { model.registerWithTrackers() }
		}
		.disabled(!model.canControl)
		.fixedSize()
	}

	private func amount(_ title: LocalizedStringKey, _ value: String) -> some View {
		LabeledContent(title) {
			Text(value)
				.monospacedDigit()
		}
		.accessibilityElement(children: .combine)
	}
}

/// The speeds of the last samples, both on the same scale.
private struct TrafficGraph: View {
	let speedsIn: [UInt64]
	let speedsOut: [UInt64]

	var body: some View {
		Chart {
			line(speedsOut, String(localized: "out"))
			line(speedsIn, String(localized: "in"))
		}
		.chartXAxis(.hidden)
		.chartYAxis(.hidden)
		.chartYScale(domain: 0...max(Double(max(speedsIn.max() ?? 0, speedsOut.max() ?? 0)), 1))
		.frame(height: 80)
		.accessibilityElement()
		.accessibilityLabel("Traffic graph")
	}

	@ChartContentBuilder
	private func line(_ speeds: [UInt64], _ direction: String) -> some ChartContent {
		ForEach(speeds.indices, id: \.self) { index in
			LineMark(x: .value("Time", index), y: .value("Speed", Double(speeds[index])), series: .value("Direction", direction))
				.foregroundStyle(by: .value("Direction", direction))
		}
	}
}
