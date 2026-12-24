import BobukUpdates
import Foundation
import Testing
import TingCore
@testable import Ting

/// Ting's wiring of BobukKit's updates: the identity, the menu titles and that a Homebrew copy never
/// creates Sparkle. The runner and the brew flow are tested in BobukKit.
@MainActor
@Suite struct UpdateServiceTests {
    private let install = HomebrewInstall(prefix: URL(fileURLWithPath: "/opt/homebrew"),
                                          record: URL(fileURLWithPath: "/opt/homebrew/Caskroom/ting/0.7.3/Ting.app"),
                                          app: URL(fileURLWithPath: "/Applications/Ting.app"),
                                          cask: AppUpdateIdentity.ting.cask)

    @Test func tingIdentity() {
        let ting = AppUpdateIdentity.ting
        #expect(ting.displayName == "Ting")
        #expect(ting.executableName == "Ting")
        #expect(ting.cask.name == "ting")
        #expect(ting.cask.tap == "bobuk-io/tap/ting")
        #expect(ting.cask.appBundleName == "Ting.app")
        #expect(HomebrewUpdate.arguments(for: ting.cask) == ["upgrade", "--cask", "--greedy", "bobuk-io/tap/ting"])
        #expect(ting.bundleIdentifier == "io.bobuk.ting")
        #expect(ting.keptNotice == "Settings, bindings and micro-apps are kept.")
        // The run folder of earlier Ting versions, so a restart after an update finds its run.
        #expect(ting.runBase == FileManager.default.temporaryDirectory.appendingPathComponent("io.bobuk.ting.homebrew-update"))
    }

    @Test func homebrewChoiceStartsNoSparkle() {
        var made = 0
        let service = UpdateService(app: .ting, choice: .homebrew(install), palette: TingPickerStyle.palette,
                                    makeSparkle: { made += 1; return FakeSparkle() })
        #expect(made == 0)
        #expect(service.homebrew == install)
        #expect(!service.isAvailable)
        #expect(service.menuTitle == "Update Ting via Homebrew…")
    }

    @Test func sparkleAndNone() {
        var made = 0
        let sparkle = UpdateService(app: .ting, choice: .sparkle, makeSparkle: { made += 1; return FakeSparkle() })
        #expect(made == 1)
        #expect(sparkle.isAvailable)
        #expect(sparkle.homebrew == nil)
        #expect(sparkle.menuTitle == "Check for Updates…")
        #expect(sparkle.automaticallyChecks)

        let none = UpdateService(app: .ting, choice: .none, makeSparkle: { made += 1; return FakeSparkle() })
        #expect(made == 1)
        #expect(!none.isAvailable)
        #expect(none.menuTitle == nil)
    }

    /// `swift test` runs no app bundle: the shared service has no updates and creates no Sparkle.
    @Test func developmentBuildHasNoUpdates() {
        #expect(UpdateService.shared.choice == .none)
        #expect(UpdateService.shared.menuTitle == nil)
    }

    // MARK: Ting.app replaced under the running Ting (#137)

    /// The state of Ting's Homebrew window, set by the test.
    private final class HomebrewWindow { var state = BuiltInUpdateRestart.Homebrew() }

    private func harness() -> (ReplacementHarness, BuiltInUpdateRestart, HomebrewWindow) {
        let window = HomebrewWindow()
        let updater = BuiltInUpdateRestart(homebrew: { window.state })
        return (ReplacementHarness(updater: updater), updater, window)
    }

    @Test func aHomebrewUpdateRestartsTingWithoutThePrompt() {
        let (harness, _, window) = harness()
        window.state.isRunning = true
        harness.disk.replace()
        harness.monitor.poll()
        #expect(harness.monitor.restartRequired, "actions still say why they do not work")
        #expect(!harness.monitor.offersRestart)
        harness.monitor.restart()
        #expect(harness.events.isEmpty, "no quit in the middle of brew")
        window.state = .init(isRunning: false, isRestarting: true)
        harness.monitor.poll()
        #expect(harness.events.isEmpty)
    }

    @Test func aHomebrewUpdateThatFailedAfterTheReplacementPrompts() {
        let (harness, _, window) = harness()
        window.state.isRunning = true
        harness.disk.replace()
        harness.monitor.poll()
        window.state.isRunning = false
        harness.monitor.poll()
        harness.monitor.poll()
        #expect(harness.events == ["prompt"])
        harness.monitor.restart()
        #expect(harness.events == ["prompt", "prepare", "hide", "quit"])
    }

    /// Unsaved Scratchpad text stops the quit after a Homebrew update. The update helper goes on
    /// waiting for Ting to end and then starts the new copy: a second helper would start it twice.
    @Test func aStoppedHomebrewRestartPromptsAndLeavesTheRelaunchToTheUpdateHelper() {
        let (harness, _, window) = harness()
        window.state.isRestarting = true
        harness.disk.replace()
        harness.monitor.poll()
        #expect(harness.events.isEmpty)
        harness.monitor.terminationCancelled()
        #expect(harness.events == ["prompt"])
        harness.monitor.restart()
        #expect(harness.events == ["prompt", "hide", "quit"])
    }

    /// The copy that the update helper starts to show the result is a new process: clean, and its
    /// finished run does not hide a later replacement.
    @Test func theCopyStartedByTheHelperStartsCleanAndStillMonitors() {
        let run = AppUpdateIdentity.ting.runBase.appendingPathComponent(UUID().uuidString).path
        for argument in ["--homebrew-update-log", "--homebrew-update-viewer"] {
            #expect(HomebrewLaunch.isUpdateLaunch(["Ting", argument, run]))
        }
        #expect(!HomebrewUpdateRole.final.restarts(after: .upgraded))
        let (harness, updater, _) = harness()
        harness.monitor.poll()
        #expect(harness.events.isEmpty)
        #expect(!updater.ownsRestart)
        harness.disk.replace()
        harness.monitor.poll()
        #expect(harness.events == ["prompt"])
    }

    @Test func sparkleRestartsTingWithoutThePromptUntilItsInstallationEnds() {
        for stop in [0, 1] {
            let (harness, updater, _) = harness()
            updater.sparkle.begin()
            harness.disk.replace()
            harness.monitor.poll()
            #expect(harness.events.isEmpty)
            // The installation failed, or Ting did not quit for it.
            if stop == 0 { updater.sparkle.end() } else { harness.monitor.terminationCancelled() }
            harness.monitor.poll()
            #expect(harness.events == ["prompt"])
        }
    }

    /// Sparkle calls its delegate by these names; a changed signature would silently not be called.
    @Test func sparkleFindsTheDelegateMethods() {
        let observer = SparkleInstallObserver()
        for name in ["updater:willInstallUpdate:", "updaterWillRelaunchApplication:", "updater:didAbortWithError:",
                     "updater:didFinishUpdateCycleForUpdateCheck:error:"] {
            #expect(observer.responds(to: NSSelectorFromString(name)), "\(name)")
        }
    }
}

@MainActor
private final class FakeSparkle: SparkleUpdating {
    var automaticallyChecks = true
    var canCheck = true
    func check() {}
}
