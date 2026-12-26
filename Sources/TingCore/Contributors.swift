import Foundation

/// A person who contributed to Ting on GitHub, shown in About Ting.
public struct Contributor: Equatable, Sendable {
    /// The name on their GitHub profile.
    public var name: String
    public var login: String
    public var contributions: String

    public init(name: String, login: String, contributions: String) {
        self.name = name
        self.login = login
        self.contributions = contributions
    }

    public var profileURL: URL { URL(string: "https://github.com/\(login)")! }
}

/// The contributors in `CONTRIBUTORS.md`, in the same order; a test keeps the two in step.
public enum Contributors {
    public static let all: [Contributor] = [
        Contributor(name: "Grigory Bakunov", login: "bobuk", contributions: "Author and maintainer"),
        // Poppa is pull request #122, overlapping Poppa bursts #125; the clickable micro-app running toast is #119;
        // the ⌘K menu at the gear and the fitted launcha window are #128; Lingva is #129; hotkeys of missing micro-apps switched off are #130;
        // the launcha search kept after closing is #132; final micro-app toasts and notify-only banners are #136;
        // the expression as the source of a calculation is #138; the panel actions list that closes at once is #135;
        // fixed padding and the window header in Scratchpad are #140.
        Contributor(name: "Pavel Alay", login: "pavel-alay",
                    contributions: "launcha files, folder access, iCloud Drive, ignored files, System Settings panes, micro-app hotkeys, AI effort, Emojja, terminal output, clickable footer hints, the My Schedule hotkey, resizable My Schedule, Poppa and overlapping bursts, clickable micro-app running toast, ⌘K menus at the gear, the fitted launcha window, the Lingva translator, hotkeys of missing micro-apps switched off, the launcha search kept after closing, how long final micro-app toasts stay, with banners only from notify steps, the expression as the source of a calculation in Clipbawd, the panel actions list that closes at once and stays on the screen, fixed padding and the window header in Scratchpad, calendar ideas for My Schedule from ting-ext"),
        // Pull requests #1, #2, #4, #115 and #116.
        Contributor(name: "Андрей", login: "lost-illusion",
                    contributions: "Clipboard history (Clipbawd), the launcha converter, links in micro-app results, Chatta over an OpenAI-compatible API, local models in Configure Ting"),
        Contributor(name: "Serhiy Zabolotnyy", login: "Disconnecter", contributions: "Window management, My Schedule, Micro-app Gallery, Calendar capture, Add Reminder"),
        Contributor(name: "Aleksei Gurianov", login: "Guria", contributions: "Reopening windows of running apps"),
        Contributor(name: "Igor Kozlov", login: "i-kozlov", contributions: "Clipbawd image file previews, agterm window sizes"),
        Contributor(name: "Taras Martyniuk", login: "taras-mrtn", contributions: "⌘, opens Settings from the launchers"),
        Contributor(name: "avonar", login: "avonar", contributions: "Repair after wake, diagnostic logs, ⇧↩ in Chatta, Shortcuts in launcha, panels on the active Space"),
        Contributor(name: "Andrey Oskin", login: "mjh-sakh", contributions: "The leader menu across Spaces"),
        Contributor(name: "daoktar", login: "daoktar", contributions: "Micro-app icons"),
        Contributor(name: "Dmitrii Kurunov", login: "kdimtriCP", contributions: "Images pasted into Chatta"),
        Contributor(name: "Alex", login: "dreamw0rk", contributions: "Custom meeting servers and TrueConf"),
        Contributor(name: "lmn451", login: "lmn451", contributions: "Respect Stage Manager, Toggle macOS Theme, launcha responsive during Spotlight startup"),
        Contributor(name: "Slava Mednikov", login: "GektorGrom", contributions: "Symlinked config files"),
        Contributor(name: "Oleh Lomaka", login: "olomix", contributions: "Two-thirds window commands"),
        // Pull request #117.
        Contributor(name: "DK", login: "Dimentium", contributions: "Widga desktop widgets"),
    ]
}
