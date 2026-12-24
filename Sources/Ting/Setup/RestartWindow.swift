// "Ting was updated and needs to restart": shown once when Ting.app was replaced under the running
// Ting (#137), and again only when a restart the person asked for could not be prepared.
import AppKit
import BobukSystem
import BobukUI
import SwiftUI
import TingCore

@MainActor
final class RestartPromptController {
    private let monitor: AppReplacementMonitor
    private lazy var hosted: HostedWindowController = {
        let hosted = HostedWindowController(window: {
            let window = ChromeWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 180), theme: .ting, resizable: false)
            window.title = "Restart Ting"
            window.isMovableByWindowBackground = true
            window.level = .floating
            window.hidesOnDeactivate = false
            return window
        }, rootView: { [monitor, weak self] in
            RestartPromptView(monitor: monitor, onLater: { self?.close() })
        })
        hosted.sizesToFitContent = true
        // The strip's close button and ⌘W mean Later too.
        hosted.onClose = { [monitor] in monitor.later() }
        return hosted
    }()

    init(monitor: AppReplacementMonitor) { self.monitor = monitor }

    /// Without `activate` the window comes to the front but leaves the keyboard where it is: the
    /// person may be typing when an update in Terminal replaces Ting.
    func show(activate: Bool) {
        if activate { hosted.show() } else { prepare().orderFrontRegardless() }
    }

    func close() { hosted.close() }

    /// Builds the window without showing it (tests).
    @discardableResult
    func prepare() -> NSWindow { hosted.prepare() }
}

struct RestartPromptView: View {
    let monitor: AppReplacementMonitor
    let onLater: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AppReplacementText.title).font(.headline)
            Text("Until then, window commands, key presses and other actions that use Accessibility do not work. "
                 + "Ting keeps its permissions and settings.")
                .font(.callout)
                .foregroundStyle(Color.tingMuted)
                .fixedSize(horizontal: false, vertical: true)
            // Always in the layout: the fixed window has room for a failure that comes later.
            Text(monitor.failure.map { "Could not restart: \($0)" } ?? " ")
                .font(.callout)
                .foregroundStyle(Color.tingAmber)
                .lineLimit(3, reservesSpace: true)
                .accessibilityHidden(monitor.failure == nil)
            HStack {
                Spacer()
                Button("Later", action: onLater).keyboardShortcut(.cancelAction)
                Button(monitor.failure == nil ? "Restart" : "Try Again") { monitor.restart() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .foregroundStyle(Color.tingInk)
        .tint(Color.tingAmber)
        .padding(20)
        .frame(width: 420)
        .background(Color.tingPanel)
    }
}
