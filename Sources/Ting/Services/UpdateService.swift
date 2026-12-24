// Updates through BobukKit's `UpdateService`: a copy that Homebrew manages updates with brew only,
// from a progress window, and Sparkle is not created for it at all. Every other release copy
// updates with Sparkle from the public feed (`SUFeedURL` in Info.plist), verified with the EdDSA
// public key in `SUPublicEDKey` and by Apple's code signature checks. Sparkle is not a kit
// dependency: this file holds Ting's adapter.
import AppKit
import BobukUI
import BobukUpdates
import Sparkle
import TingCore

@MainActor
final class SparkleUpdater: SparkleUpdating {
    /// Sparkle keeps its delegate weakly.
    private let delegate: SparkleInstallObserver
    private let controller: SPUStandardUpdaterController

    init(delegate: SparkleInstallObserver) {
        self.delegate = delegate
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil)
    }

    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }
    var canCheck: Bool { controller.updater.canCheckForUpdates }
    func check() { controller.checkForUpdates(nil) }
}

extension AppUpdateIdentity {
    static let ting = AppUpdateIdentity(displayName: "Ting", executableName: "Ting",
                                        cask: HomebrewCask(name: "ting", appBundleName: "Ting.app"),
                                        bundleIdentifier: "io.bobuk.ting",
                                        keptNotice: "Settings, bindings and micro-apps are kept.")
}

extension UpdateService {
    /// The updater of the running copy: Homebrew, Sparkle or nothing (development builds).
    static let shared: UpdateService = .detect(app: .ting, theme: .ting,
                                               makeSparkle: { SparkleUpdater(delegate: BuiltInUpdateRestart.shared.sparkle) })
}

/// Follows Sparkle from the start of an installation to its end.
@MainActor
final class SparkleInstallObserver: NSObject, SPUUpdaterDelegate {
    /// Sparkle installs an update and restarts Ting by itself.
    private(set) var isInstalling = false

    func begin() { isInstalling = true }
    /// The cycle ended, failed or could not quit Ting, and Ting still runs.
    func end() { isInstalling = false }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) { begin() }
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { begin() }
    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) { end() }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) { end() }
}

/// When Ting's own updater replaces the app, it also restarts it: the replacement prompt keeps quiet
/// until that flow ends without a restart (#137).
@MainActor
final class BuiltInUpdateRestart: UpdateRestartOwning {
    struct Homebrew {
        /// brew runs, started from Ting's window.
        var isRunning = false
        /// The update worked: Ting is about to quit, and the update helper then starts the new copy.
        var isRestarting = false
    }

    static let shared: BuiltInUpdateRestart = .init(homebrew: {
        let window = UpdateService.shared.homebrewWindow
        return Homebrew(isRunning: window.isRunning, isRestarting: window.model.restarting)
    })

    let sparkle = SparkleInstallObserver()
    private let homebrew: () -> Homebrew
    /// Ting did not quit after a Homebrew update. The window does not start another run after that.
    private var homebrewQuitCancelled = false

    init(homebrew: @escaping () -> Homebrew) { self.homebrew = homebrew }

    var ownsRestart: Bool {
        let homebrew = homebrew()
        return homebrew.isRunning || (homebrew.isRestarting && !homebrewQuitCancelled) || sparkle.isInstalling
    }

    var relaunchesAfterQuit: Bool { homebrew().isRestarting }

    func terminationCancelled() {
        if homebrew().isRestarting { homebrewQuitCancelled = true }
        sparkle.end()
    }
}
