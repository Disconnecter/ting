/// The sentence above the code of a micro-app that waits for approval, in the launch flow and in
/// Settings → Micro-apps → Review…. One decision serves both.
public enum MicroAppApprovalWarning: Equatable, Sendable {
    /// Neither Widga nor any widget block involves the micro-app: the wording from before Widga.
    case standard
    /// Widga is on, or a widget block names this micro-app as its source.
    case widga

    /// `widgetSources` holds the micro-app IDs that widget blocks name as their `source.micro`,
    /// read from the widget folder whether or not Widga is on.
    public static func decide(id: String, widgaEnabled: Bool, widgetSources: Set<String>) -> Self {
        widgaEnabled || widgetSources.contains(id) ? .widga : .standard
    }

    public var text: String {
        switch self {
        case .standard:
            "This file is new or changed. Ting runs its command with your full rights. Approve it only if you trust every line."
        case .widga:
            "This micro-app can run with your full rights. Enabled Widga widgets can run it once, repeatedly or continuously in the background, even while hidden. Approve only code you trust."
        }
    }
}
