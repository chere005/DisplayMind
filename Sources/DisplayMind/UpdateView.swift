import AppKit
import SwiftUI

/// The update offer, its progress and its outcome, in one small window.
struct UpdatePanel: View {
	@ObservedObject var checker: UpdateChecker

	var body: some View {
		HStack(alignment: .top, spacing: 16) {
			Image(nsImage: Branding.logo)
				.resizable().interpolation(.high)
				.frame(width: 64, height: 64)
				.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 8) {
				Text(title).font(.custom("SourceSans3-Medium", size: 13, relativeTo: .headline)).fixedSize(horizontal: false, vertical: true)
				HStack(alignment: .firstTextBaseline, spacing: 8) {
					if checker.busy { ProgressView().controlSize(.small) }
					Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
						.textSelection(.enabled)
				}
				if !checker.busy {
					HStack {
						Spacer()
						buttons
					}.padding(.top, 8)
				}
			}
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.font(.custom("SourceSans3-Regular", size: 13))
		.padding(20)
		.frame(width: 460)
	}

	private var title: String {
		switch checker.phase {
		case .idle: return "DisplayMind \(checker.installedVersion)"
		case .checking: return "Checking for Updates…"
		case .current: return "DisplayMind is up to date"
		case .available(let update): return "DisplayMind \(update.version) is available"
		case .installing(let update, _): return "Installing DisplayMind \(update.version)"
		case .relaunching(let update): return "Reopening DisplayMind \(update.version)…"
		case .failed: return "The update was not installed"
		case .limited: return "Can’t check for updates right now"
		case .unreachable: return "Couldn’t check for updates"
		}
	}

	private var message: String {
		let installed = checker.installedVersion
		switch checker.phase {
		case .idle: return "Choose Check for Updates… in the DisplayMind menu to look for a newer release."
		case .checking: return "Looking for a newer release of DisplayMind on GitHub."
		case .current: return "You’re running DisplayMind \(installed), the newest release."
		case .available: return "You have \(installed). DisplayMind downloads the update, checks that it is signed by its developer and notarized by Apple, then replaces this copy and reopens. Your presets and rules stay as they are."
		case .installing(_, let step): return step.text
		case .relaunching: return "The new version is installed. DisplayMind quits and opens it again."
		case .failed(let reason, _): return "\(reason)\n\nDisplayMind \(installed) is unchanged."
		case .limited(let until): return "GitHub is limiting update checks from this network. Try again after \(until.formatted(date: .omitted, time: .shortened))."
		case .unreachable: return "DisplayMind couldn’t read the latest release from GitHub. Check your connection and try again."
		}
	}

	@ViewBuilder private var buttons: some View {
		switch checker.phase {
		case .available:
			Button(title: "Later") { checker.dismiss() }.keyboardShortcut(.cancelAction)
			Button(title: "Install and Relaunch") { checker.install() }.keyboardShortcut(.defaultAction)
		case .failed(_, let update?):
			Button(title: "Download in Browser") { checker.openInBrowser(update) }
			Button(title: "OK") { checker.dismiss() }.keyboardShortcut(.defaultAction)
		default:
			Button(title: "OK") { checker.dismiss() }.keyboardShortcut(.defaultAction)
		}
	}
}

@MainActor final class UpdateWindow {
	private let window: NSWindow

	init(checker: UpdateChecker) {
		let view = NSHostingView(rootView: UpdatePanel(checker: checker))
		window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.titled, .closable], backing: .buffered, defer: false)
		window.title = "Software Update"
		window.isReleasedWhenClosed = false
		window.contentView = view
	}

	func show() {
		if !window.isVisible { window.center() }
		window.makeKeyAndOrderFront(nil)
		NSApplication.shared.activate(ignoringOtherApps: true)
	}

	var isVisible: Bool { window.isVisible }

	func close() { window.close() }
}
