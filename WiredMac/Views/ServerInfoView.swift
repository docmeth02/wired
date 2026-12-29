import SwiftUI

struct ServerInfoView: View {
	let session: Session

	@Environment(\.dismiss) private var dismiss

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			if let banner = session.banner {
				// The usual size is 200 x 32.
				Image(decorative: banner, scale: 1)
					.resizable()
					.scaledToFit()
					.frame(maxWidth: min(CGFloat(banner.width), 460), maxHeight: min(CGFloat(banner.height), 120), alignment: .leading)
			}

			Text(session.name)
				.font(.system(size: 20, weight: .bold))
				.accessibilityAddTraits(.isHeader)

			server

			Divider()

			Label(session.hasNewCertificate ? "Encrypted, new certificate" : "Encrypted, same certificate as last time",
				systemImage: session.hasNewCertificate ? "lock" : "checkmark.shield")
				.fontWeight(.semibold)

			certificate

			HStack {
				Spacer()
				Button("Copy Fingerprint") {
					NSPasteboard.general.clearContents()
					NSPasteboard.general.setString(session.security.fingerprint, forType: .string)
				}
				Button("Done") { dismiss() }
					.keyboardShortcut(.defaultAction)
			}
			.padding(.top, 10)
		}
		.sheetFrame(.text)
		.onAppear(perform: session.loadBanner)
	}

	private var server: some View {
		let info = session.serverInfo

		return DetailGrid {
			if !info.name.isEmpty, info.name != session.name {
				DetailRow("Name", info.name)
			}

			if !info.description.isEmpty {
				DetailRow("Description", info.description)
			}

			DetailRow("Address", session.address.url)

			if session.isConnected, let started = info.started {
				DetailRow("Uptime", String(localized: "Since \(started.relativeDescription(in: .middleOfSentence))"))
			}

			if let count = info.fileCount, let size = info.fileSize {
				DetailRow("Files", [String(localized: "\(Int(clamping: count)) files"), size.byteDescription].joinedPhrases)
			}

			DetailRow("Version", String(localized: "\(info.softwareDescription), protocol \(info.protocolVersion.description)"))
		}
	}

	private var certificate: some View {
		let security = session.security

		return DetailGrid {
			DetailRow("Connection", String(localized: "\(security.protocolVersion), \(security.cipher), \(String(security.cipherBits)) bits"))
			DetailRow("Certificate", String(localized: "\(security.certificateType), \(String(security.certificateBits)) bits, \(security.certificateHost)"))
			DetailRow("Fingerprint", security.fingerprint.inTwoLines)
		}
	}
}

extension ServerInfo {
	/// "Wired Classic 1.4" for "Wired/1.4 (…)", as the server only gives the first part of its name.
	var softwareDescription: String {
		let software = version.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces)
		let name = software.prefix { $0 != "/" }

		return (name == "Wired" ? "Wired Classic" : String(name)) + software.dropFirst(name.count).replacing("/", with: " ", maxReplacements: 1)
	}
}
