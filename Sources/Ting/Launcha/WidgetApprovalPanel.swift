// The approval of a locked widget from Launcha: one panel lists every micro-app that showing the
// widget would run without a grant for its current version, from the widget's own blocks and those
// of its enabled descendants. One confirmation approves them all, then shows the widget.
import AppKit
import BobukUI
import SwiftUI
import TingCore

/// What one confirmation approves, as Ting read the files when the panel opened.
struct WidgetApprovalReview: Equatable {
    struct Source: Equatable, Identifiable {
        let entry: MicroAppEntry
        let app: MicroApp
        /// `AppModel.approvalWarning(forMicroAppID:)`, as in the launch flow and Settings → Review….
        let warning: MicroAppApprovalWarning

        var id: String { app.id }
        var file: String { entry.file }
        /// `MicroAppEntry.contentHash`: the file and the libraries it calls.
        var hash: String { entry.contentHash }
    }

    let widgetID: String
    /// Once each, in layout order.
    let sources: [Source]

    /// The grants of one confirmation, by micro-app ID.
    var grants: [String: String] {
        Dictionary(sources.map { ($0.id, $0.hash) }, uniquingKeysWith: { first, _ in first })
    }

    /// The warning all sources share, shown once above the list; nil when they differ.
    var sharedWarning: MicroAppApprovalWarning? {
        let warnings = Set(sources.map { $0.warning.text })
        return warnings.count == 1 ? sources.first?.warning : nil
    }
}

/// Puts the widget approval on screen: `WidgetApprovalPanel` in the app, a recorder in tests.
@MainActor protocol WidgetApprovalPresenting: AnyObject {
    /// Shows `review`. Exactly one of `onApprove` (the person confirmed) and `onCancel` (Esc, ⌘W,
    /// Cancel, a click elsewhere, or a newer review) runs, after the panel closed.
    func present(_ review: WidgetApprovalReview, showHeader: Bool,
                 onApprove: @escaping () -> Void, onCancel: @escaping () -> Void)
}

/// A `BobukPanel` near the upper third of the screen, like the micro-app flow.
@MainActor final class WidgetApprovalPanel: WidgetApprovalPresenting {
    private let presentsWindow: Bool
    private var panel: BobukPanel?
    private var hosting: NSHostingView<WidgetApprovalView>?
    /// The review on screen, or waiting for an answer without a window (tests).
    private(set) var review: WidgetApprovalReview?
    private var onApprove: (() -> Void)?
    private var onCancel: (() -> Void)?

    init(presentsWindow: Bool = true) {
        self.presentsWindow = presentsWindow
    }

    func present(_ review: WidgetApprovalReview, showHeader: Bool,
                 onApprove: @escaping () -> Void, onCancel: @escaping () -> Void) {
        // A newer review replaces an open one, which counts as cancelled.
        finish(approved: false)
        self.review = review
        self.onApprove = onApprove
        self.onCancel = onCancel
        guard presentsWindow else { return }
        let view = WidgetApprovalView(review: review, showHeader: showHeader,
                                      onApprove: { [weak self] in self?.approve() },
                                      onCancel: { [weak self] in self?.dismiss(.programmatic) })
        let panel = self.panel ?? makePanel()
        let hosting: NSHostingView<WidgetApprovalView>
        if let existing = self.hosting {
            existing.rootView = view
            hosting = existing
        } else {
            hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []
            panel.contentView = hosting
            self.hosting = hosting
        }
        let size = hosting.fittingSize
        panel.place(size: NSSize(width: WidgetApprovalView.width, height: size.height), anchor: .upper())
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    /// ⌘↩, the Approve button or the footer hint.
    func approve() {
        finish(approved: true)
    }

    /// Esc, ⌘W, Cancel and a click elsewhere refuse: nothing is approved and nothing is shown.
    func dismiss(_ reason: BobukPanel.DismissReason) {
        finish(approved: false)
    }

    private func finish(approved: Bool) {
        let action = approved ? onApprove : onCancel
        review = nil
        onApprove = nil
        onCancel = nil
        // The hosting view stays: this may run inside one of its own button actions.
        panel?.orderOut(nil)
        action?()
    }

    private func makePanel() -> BobukPanel {
        let panel = BobukPanel(contentRect: NSRect(x: 0, y: 0, width: WidgetApprovalView.width, height: 400), kind: .launcher)
        panel.bindTheme(.ting)
        panel.onDismiss = { [weak self] reason in self?.dismiss(reason) }
        panel.onCommandKey = { [weak self] _, command in
            guard command == .commandReturn else { return false }
            self?.approve()
            return true
        }
        self.panel = panel
        return panel
    }
}

struct WidgetApprovalView: View {
    static let width = CGFloat(MicroAppPanelLayout.defaultCardWidth)
    /// The list scrolls beyond this height.
    static let maxListHeight: CGFloat = 460

    let review: WidgetApprovalReview
    var showHeader = true
    let onApprove: () -> Void
    let onCancel: () -> Void

    /// The footer: each command calls what its key calls (`approve()` for ⌘↩, `dismiss` for Esc).
    static func footerCommands(onApprove: @escaping () -> Void, onCancel: @escaping () -> Void) -> [PanelFooterCommand] {
        [.init("⌘↩", "approve and show", spoken: "approve the widget and show it", perform: onApprove),
         .init("esc", "cancel", perform: onCancel)]
    }

    var body: some View {
        let shared = review.sharedWarning
        Card(title: "widget \(review.widgetID)", showHeader: showHeader, width: Self.width,
             footer: Self.footerCommands(onApprove: onApprove, onCancel: onCancel)) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text("Showing this widget runs the micro-apps below. One approval covers each version here, in Settings and in Widga.")
                    .font(.system(size: 12)).foregroundStyle(Color.tingMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if let shared { ApprovalWarningText(warning: shared) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(review.sources.enumerated()), id: \.element.id) { index, source in
                            if index > 0 { Divider() }
                            VStack(alignment: .leading, spacing: 8) {
                                if shared == nil { ApprovalWarningText(warning: source.warning) }
                                ApprovalDetails(app: source.app, file: source.file, maxCodeHeight: Self.maxCodeHeight)
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("micro-app \(source.app.shownName), file \(source.file)")
                        }
                    }
                    .padding(.trailing, 4)
                }
                .frame(height: listHeight)
                HStack {
                    Spacer()
                    Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                    Button("Approve and Show", action: onApprove)
                        .keyboardShortcut(.return, modifiers: .command)
                        .controlSize(.small)
                }
            }
        }
    }

    private static let maxCodeHeight: CGFloat = 220

    private var title: String {
        review.sources.count == 1 ? "Approve the micro-app of this widget?"
            : "Approve the \(review.sources.count) micro-apps of this widget?"
    }

    /// The details of every source, up to `maxListHeight`.
    private var listHeight: CGFloat {
        let content = review.sources.reduce(CGFloat(0)) { sum, source in
            let warning: CGFloat = review.sharedWarning == nil ? 40 : 0
            return sum + warning + 84 + ApprovalDetails.codeHeight(source.app, maximum: Self.maxCodeHeight) + 25
        }
        return min(Self.maxListHeight, content)
    }
}
