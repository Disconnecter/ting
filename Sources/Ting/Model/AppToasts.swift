// Every toast of Ting goes through `AppToasts`: the ordinary notifications and the capsule of a
// `running_panel: toast` micro-app run share BobukKit's one `ToastController`.
import BobukCore
import BobukUI
import Foundation

/// Puts a toast on screen: BobukKit's `ToastController` in the app, a recorder in tests.
@MainActor protocol ToastPresenting: AnyObject {
    var isVisible: Bool { get }
    /// The toasts on screen, oldest first.
    var entries: [ToastEntry] { get }
    /// `duration` counts from the user's next input; nil keeps the toast until `hide()` or the next
    /// `show`. The first click on a toast with `onClick` hides it, then runs the action.
    @discardableResult
    func show(_ message: String, kind: ToastKind, indicator: ToastIndicator?, duration: TimeInterval?,
              onClick: (@MainActor () -> Void)?) -> ToastStack.Admission
    func hide()
}

extension ToastController: ToastPresenting {}

/// The presenter of an app model without windows (tests): keeps the toasts, shows nothing. A real
/// toast of a test would stay on the person's screen until the whole test run ends, because its
/// timer goes away with the model.
@MainActor final class OffscreenToasts: ToastPresenting {
    private var stack = ToastStack()
    var isVisible: Bool { !stack.isEmpty }
    var entries: [ToastEntry] { stack.entries }

    @discardableResult
    func show(_ message: String, kind: ToastKind, indicator: ToastIndicator?, duration: TimeInterval?,
              onClick: (@MainActor () -> Void)?) -> ToastStack.Admission {
        stack.push(message, kind: kind, duration: duration, at: ProcessInfo.processInfo.systemUptime)
    }

    func hide() { stack.removeAll() }
}

@MainActor final class AppToasts {
    let presenter: ToastPresenting
    /// A click on the running capsule (the Running panel of the run).
    var onOpenRunning: (() -> Void)?
    /// The toast of the spinner last shown; nil once the run ended.
    private var capsule: ToastEntry.ID?

    init(presenter: ToastPresenting) {
        self.presenter = presenter
    }

    /// Whether the spinner of a micro-app run is on screen.
    var runningVisible: Bool {
        guard let capsule else { return false }
        return presenter.entries.contains { $0.id == capsule }
    }

    /// An ordinary notification of the given kind: a confirmation stays 3 s after the user's next
    /// input, a warning or an error 6 s. While the spinner is on screen it is dropped: the spinner
    /// says that a run works and is the way to its Running panel. `duration` replaces the kind's own.
    func show(_ message: String, kind: ToastKind, duration: TimeInterval? = nil) {
        guard !runningVisible else { return }
        capsule = nil
        presenter.show(message, kind: kind, indicator: nil, duration: duration ?? kind.defaultDuration, onClick: nil)
    }

    /// The capsule of a `running_panel: toast` run (`MicroAppFlowController.onStatus`); `nil` hides it.
    /// `doneDuration` is how long the ✓ stays after the user's next input (`microApps.keepToastsFor`).
    func showStatus(_ status: MicroAppStatus?, doneDuration: TimeInterval) {
        switch status {
        case .running(let name):
            // Stays until the run ends or the click; the click hides only the capsule.
            capsule = Self.id(presenter.show(name, kind: .confirmation, indicator: .progress, duration: nil, onClick: { [weak self] in
                self?.onOpenRunning?()
            }))
        case .done(let name):
            // The ✓ confirmation replaces the spinner in place, lets clicks through and hides after `doneDuration`.
            // From here on it is an ordinary toast: others stack below it.
            capsule = nil
            presenter.show(name, kind: .confirmation, indicator: .success, duration: doneDuration, onClick: nil)
        case nil:
            // Only with the spinner on screen: never a stack of ordinary toasts without it.
            guard runningVisible else { capsule = nil; return }
            capsule = nil
            // The presenter hides the whole stack: warnings and errors come back, their time starts again.
            let kept = presenter.entries.filter { $0.kind != .confirmation }
            presenter.hide()
            for toast in kept {
                presenter.show(toast.message, kind: toast.kind, indicator: nil, duration: toast.duration, onClick: nil)
            }
        }
    }

    private static func id(_ admission: ToastStack.Admission) -> ToastEntry.ID? {
        if case .added(let entry, _) = admission { return entry.id }
        return nil
    }
}
