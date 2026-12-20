// What a person reviews before approving a micro-app version: shared by the launch flow's
// approval card, Settings → Micro-apps → Review… and Launcha's widget approval panel.
import SwiftUI
import TingCore
import BobukUI

/// The sentence of `MicroAppApprovalWarning` above the code under review.
struct ApprovalWarningText: View {
    let warning: MicroAppApprovalWarning

    var body: some View {
        Text(warning.text)
            .font(.system(size: 12)).foregroundStyle(Color.tingMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What a person reviews before approving one micro-app version: its name, file, tools, what it
/// reads and sends, and its whole code with the libraries it calls.
struct ApprovalDetails: View {
    let app: MicroApp
    let file: String
    /// The code grows with its lines up to this height, then scrolls.
    var maxCodeHeight: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    MonoLabel("name", size: 9, weight: .regular).foregroundStyle(Color.tingMuted)
                    Text(app.shownName).font(.system(size: 12, weight: .medium))
                }
                GridRow {
                    MonoLabel("file", size: 9, weight: .regular).foregroundStyle(Color.tingMuted)
                    Text(file).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                }
                if !app.tools.isEmpty {
                    GridRow {
                        MonoLabel("tools", size: 9, weight: .regular).foregroundStyle(Color.tingMuted)
                        Text(app.tools.joined(separator: ", ")).font(.system(size: 12, design: .monospaced))
                    }
                }
                if !app.requiredContext.isEmpty {
                    GridRow {
                        MonoLabel("reads", size: 9, weight: .regular).foregroundStyle(Color.tingMuted)
                        Text(app.requiredContext.map(\.summary).joined(separator: ", ")).font(.system(size: 12))
                    }
                }
                if app.readsClipboardHistory {
                    GridRow {
                        MonoLabel("reads", size: 9, weight: .regular).foregroundStyle(Color.tingMuted)
                        Text("Clipbawd clipboard history; steps may send it to other services").font(.system(size: 12))
                    }
                }
                if app.sendsInput {
                    GridRow {
                        MonoLabel("sends", size: 9, weight: .regular).foregroundStyle(Color.tingMuted)
                        Text("key presses and text to the app in front").font(.system(size: 12))
                    }
                }
            }
            MonoLabel(app.command == nil ? "file" : "command", size: 9, weight: .regular).foregroundStyle(Color.tingMuted).padding(.top, 4)
            SelectableText(text: app.approvalText, monospaced: true, takesFocus: false)
                .frame(height: Self.codeHeight(app, maximum: maxCodeHeight))
                .background(Color.tingInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    /// Grows with the code, then scrolls.
    static func codeHeight(_ app: MicroApp, maximum: CGFloat = 300) -> CGFloat {
        let lines = app.approvalText.split(separator: "\n", omittingEmptySubsequences: false).count
        return min(maximum, max(44, CGFloat(lines) * 16 + 16))
    }
}
