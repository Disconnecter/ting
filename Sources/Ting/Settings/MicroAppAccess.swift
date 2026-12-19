import SwiftUI
import TingCore

/// Keep the reviewed snapshot fixed even if the catalog changes while the sheet is open.
struct MicroAppAccess: View {
    @Environment(AppModel.self) private var model
    let entry: MicroAppEntry
    @State private var review: Review?

    struct Review: Identifiable {
        let id = UUID()
        let entry: MicroAppEntry
        let app: MicroApp
        let warning: MicroAppApprovalWarning
    }

    /// What Review… opens: the entry as it is now, with the same warning decision as the launch flow.
    static func review(of entry: MicroAppEntry, model: AppModel) -> Review? {
        guard let app = entry.app, !entry.contentHash.isEmpty else { return nil }
        return Review(entry: entry, app: app, warning: model.approvalWarning(forMicroAppID: app.id))
    }

    var body: some View {
        if let app = entry.app, !entry.contentHash.isEmpty {
            let approved = model.isMicroAppApproved(entry)
            Button(approved ? "Revoke" : "Review…") {
                if approved {
                    model.setMicroAppApproval(entry, approved: false)
                } else {
                    review = Self.review(of: entry, model: model)
                }
            }
            .controlSize(.small)
            .accessibilityLabel(approved ? "Revoke approval for \(app.id)" : "Review \(app.id)")
            .help(approved ? "Revoke approval throughout Ting and stop widgets using this micro-app."
                           : "Review the code and approve this version throughout Ting.")
            .sheet(item: $review) { snapshot in
                ApprovalBody(app: snapshot.app, file: snapshot.entry.file, warning: snapshot.warning, onApprove: {
                    review = nil
                    model.setMicroAppApproval(snapshot.entry, approved: true)
                }, onCancel: { review = nil })
                .padding(20)
                .frame(width: 560)
            }
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }
}
