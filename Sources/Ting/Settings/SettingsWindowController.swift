// The Settings window: BobukKit's `ChromeWindow` in Ting's palette. The window draws the accent
// line and the strip with its close button (also ⌘W); the content fills the window's body.
import AppKit
import BobukUI
import Observation
import SwiftUI
import TingCore

@MainActor
@Observable
final class SettingsNavigation {
    var page: SettingsPage = .general
    /// What the page shows first, such as `micro:<id>` on Micro-apps.
    var target: String?
    var requestID = 0

    func select(_ page: SettingsPage, target: String? = nil) {
        self.page = page
        self.target = target
        requestID += 1
    }
}

@MainActor
enum SettingsWindow {
    static let title = "Ting Settings"
    static let identifier = NSUserInterfaceItemIdentifier("io.bobuk.ting.settings")
    static let frameName = "io.bobuk.ting.settings.frame"
    /// The pages are laid out for at least this much room below the strip.
    static let minimumContentSize = NSSize(width: 900, height: 600)

    /// A Settings window whose body is `contentSize`. The content is added by the caller.
    static func make(contentSize: NSSize = NSSize(width: 1040, height: 720), theme: ThemeStore? = nil) -> ChromeWindow {
        let window = ChromeWindow(contentRect: NSRect(origin: .zero, size: ChromeMetrics.windowSize(forBody: contentSize)),
                                  theme: theme ?? .ting, resizable: true)
        window.title = title
        window.identifier = identifier
        window.contentMinSize = ChromeMetrics.windowSize(forBody: minimumContentSize)
        return window
    }
}

/// The one Settings window. Its content is released on close, so a shortcut recorder cannot keep
/// intercepting keys.
@MainActor
final class SettingsWindowController {
    private let hosted: HostedWindowController
    let navigation = SettingsNavigation()

    init(model: AppModel, remembersFrame: Bool = true) {
        let nav = navigation
        hosted = HostedWindowController(frameName: remembersFrame ? SettingsWindow.frameName : nil,
                                        releasesContentOnClose: true,
                                        window: { SettingsWindow.make(theme: model.theme) },
                                        rootView: { SettingsRoot(navigation: nav).environment(model) })
    }

    var window: NSWindow? { hosted.window }

    func show(page: SettingsPage? = nil, target: String? = nil, activate: Bool = true) {
        if let page {
            navigation.select(page, target: target)
        } else if !hosted.isOpen {
            navigation.page = .general
        }
        hosted.show(activate: activate)
    }

    func close() { hosted.close() }
}
