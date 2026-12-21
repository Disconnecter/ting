// The footer of every Ting panel (launcha, Clipbawd, Emojja, My Schedule, the leader menu and the
// micro-app panels): an amber rule, then one row of key/action pairs, an optional note and the
// Settings gear. Each pair is a button that does what its key does, with the gear's hover plate.
import AppKit
import SwiftUI
import BobukUI

/// One key/action pair of a panel footer.
struct PanelFooterCommand: Identifiable {
    /// The key as the panel's keyboard takes it: `↩`, `⌘↩`, `⇧⌘⌫`, `esc`.
    let keys: String
    /// What the key does, in lowercase: `paste`, `open link`.
    let action: String
    /// For VoiceOver and the tooltip when the action alone is not clear, such as `previous group`.
    let spoken: String?
    /// The handler the key calls, with the panel's current selection and settings.
    let perform: () -> Void

    init(_ keys: String, _ action: String, spoken: String? = nil, perform: @escaping () -> Void) {
        self.keys = keys
        self.action = action
        self.spoken = spoken
        self.perform = perform
    }

    var id: String { "\(keys) \(action)" }
    /// The text a person reads: `⌘↩ copy`.
    var text: String { id }
    var accessibilityLabel: String { "\(spoken ?? action), \(keys)" }
}

/// The trailing gear: Settings, or the panel's own settings page.
struct PanelFooterSettings {
    var label = "Settings"
    var help = "Settings · ⌘,"
    let action: () -> Void
}

/// A footer target drawn as hovered without a pointer. Offscreen renders (tests, screenshots) set it
/// with `panelFooterHover`; SwiftUI's own hover needs the window server and a real pointer.
enum PanelFooterTarget: Hashable {
    case command(String)
    case settings
}

private struct PanelFooterHoverKey: EnvironmentKey {
    static let defaultValue: PanelFooterTarget? = nil
}

extension EnvironmentValues {
    /// Draws one footer target as hovered; nil in the app.
    var panelFooterHover: PanelFooterTarget? {
        get { self[PanelFooterHoverKey.self] }
        set { self[PanelFooterHoverKey.self] = newValue }
    }
}

struct PanelFooter: View {
    let commands: [PanelFooterCommand]
    /// Muted text that is not a command, before the gear: Clipbawd's "this session only".
    var note: String?
    var settings: PanelFooterSettings?
    @Environment(\.panelTextScale) private var scale

    /// The gear's size, and the height of each key/action target: one row of the footer.
    static let targetHeight: CGFloat = 22
    /// Space between the plate and the text of a target; the plate reaches into the gap between targets.
    static let platePadding: CGFloat = 5
    static let plateRadius: CGFloat = 5
    /// The gap above and below the rule.
    static let ruleSpacing: CGFloat = 10

    /// The height of the footer below the panel's content when its commands fit one row.
    static func height(scale: CGFloat) -> CGFloat { ruleSpacing + 1 + ruleSpacing + targetHeight * scale }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Color.tingAmber.opacity(0.3)).frame(height: 1)
                .padding(.top, Self.ruleSpacing)
                .accessibilityHidden(true)
            HStack(alignment: .center, spacing: 8 * scale) {
                PanelFooterFlow(spacing: (PickerMetrics.footerSpacing - 2 * Self.platePadding) * scale,
                                lineSpacing: PickerMetrics.footerLineSpacing * scale) {
                    ForEach(commands) { PanelFooterButton(command: $0) }
                }
                // The first key lines up with the panel's content; its plate reaches into the card's padding.
                .padding(.leading, -Self.platePadding * scale)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let note {
                    PanelFooterText(note)
                        .foregroundStyle(Color(nsColor: TingPickerStyle.palette.secondary))
                        .fixedSize()
                }
                if let settings { PanelFooterGear(settings: settings) }
            }
            .padding(.top, Self.ruleSpacing)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shortcuts")
    }
}

/// The footer's one font: mono at BobukKit's footer size, scaled with the panel text.
private struct PanelFooterText: View {
    let text: String
    var weight: Font.Weight = .regular
    @Environment(\.panelTextScale) private var scale

    init(_ text: String, weight: Font.Weight = .regular) {
        self.text = text
        self.weight = weight
    }

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: PickerMetrics.footerFontSize * scale, weight: weight, design: .monospaced))
            .lineLimit(1)
    }
}

/// The key in ink, the action muted (ink while hovered).
struct PanelFooterLabel: View {
    let keys: String
    let action: String
    var highlighted = false
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        let palette = TingPickerStyle.palette
        HStack(alignment: .firstTextBaseline, spacing: 4 * scale) {
            PanelFooterText(keys, weight: .medium).foregroundStyle(Color(nsColor: palette.text))
            PanelFooterText(action).foregroundStyle(Color(nsColor: highlighted ? palette.text : palette.secondary))
        }
        .fixedSize()
    }
}

/// A key/action pair that works like its key on a click, without taking keyboard focus.
struct PanelFooterButton: View {
    let command: PanelFooterCommand
    @State private var hovering = false
    @Environment(\.panelFooterHover) private var shownHover
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        let lit = hovering || shownHover == .command(command.id)
        Button(action: command.perform) {
            PanelFooterLabel(keys: command.keys, action: command.action, highlighted: lit)
                .padding(.horizontal, PanelFooter.platePadding * scale)
                .frame(height: PanelFooter.targetHeight * scale)
                .background(PanelFooterPlate(lit: lit))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The panel owns the keys: with macOS keyboard navigation on, a focused hint would ring and take them.
        .focusable(false)
        .onHover { hovering = $0 }
        .help(command.spoken.map { "\($0) · \(command.keys)" } ?? command.text)
        .accessibilityLabel(command.accessibilityLabel)
    }
}

/// The hover plate of BobukKit's `GlyphButton`: ink at 10% in a 5-point rounded rectangle.
private struct PanelFooterPlate: View {
    let lit: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: PanelFooter.plateRadius)
            .fill(Color(nsColor: TingPickerStyle.palette.text).opacity(lit ? 0.1 : 0))
    }
}

private struct PanelFooterGear: View {
    let settings: PanelFooterSettings
    @Environment(\.panelFooterHover) private var shownHover
    /// The actions menu shows, after ⌘K or a click: the gear looks as it does under the pointer.
    @State private var lit = false

    var body: some View {
        let palette = TingPickerStyle.palette
        let size = PanelFooter.targetHeight
        Group {
            if shownHover == .settings {
                // Only offscreen renders take this path; it never changes in the app.
                PanelFooterLitGear().accessibilityLabel(settings.label)
            } else {
                // The button stays mounted while the menu tracks, so it keeps its own hover: AppKit
                // sends no new "entered" to a pointer that did not move.
                GlyphButton(.settings, label: settings.label, help: settings.help, palette: palette,
                            width: size, height: size, glyphSize: 13, action: settings.action)
                    .focusable(false)
                    .overlay {
                        if lit {
                            // The panel's surface covers the button, whose own plate may be lit too.
                            PanelFooterLitGear()
                                .background(Color(nsColor: palette.surface))
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            }
        }
        .background(PanelFooterGearMarker(lit: $lit))
    }
}

/// `GlyphButton`'s gear as it looks under the pointer.
private struct PanelFooterLitGear: View {
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        let size = PanelFooter.targetHeight * scale
        GlyphImage(.settings, size: 13 * scale)
            .foregroundStyle(Color(nsColor: TingPickerStyle.palette.text))
            .frame(width: size, height: size)
            .background(PanelFooterPlate(lit: true))
    }
}

/// Marks where the gear is and lights it while the actions menu shows (`PanelActionsGearView`).
private struct PanelFooterGearMarker: NSViewRepresentable {
    @Binding var lit: Bool

    func makeNSView(context: Context) -> PanelActionsGearView { PanelActionsGearView() }

    func updateNSView(_ view: PanelActionsGearView, context: Context) {
        let lit = $lit
        view.onLit = { lit.wrappedValue = $0 }
    }
}

/// Footer targets in a row; whole targets wrap onto another row only when the panel is too narrow.
struct PanelFooterFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    /// Deterministic placement, also measured by tests.
    static func frames(sizes: [CGSize], width: CGFloat, spacing: CGFloat, lineSpacing: CGFloat) -> [CGRect] {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        return sizes.map { size in
            if x > 0 && x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            return frame
        }
    }

    private func frames(width: CGFloat?, subviews: Subviews) -> [CGRect] {
        Self.frames(sizes: subviews.map { $0.sizeThatFits(.unspecified) }, width: width ?? .infinity,
                    spacing: spacing, lineSpacing: lineSpacing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(width: proposal.width, subviews: subviews)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? frames.map(\.maxX).max() ?? 0
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = frames(width: bounds.width, subviews: subviews)
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}
