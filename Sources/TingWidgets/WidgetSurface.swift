import SwiftUI
import TingCore
import TingWidga
import TingWidgaUI

enum WidgetHighlight {
    case neutral, root, linked
    var color: Color {
        switch self {
        case .neutral: .gray
        case .root: .green
        case .linked: .yellow
        }
    }
}

struct WidgetSurface: View {
    let widget: WidgetDefinition
    let snapshot: WidgetSnapshot
    var failure: WidgetRuntimeState?
    var isEditing = false
    var revealed = false
    var highlight: WidgetHighlight = .neutral
    var onHover: ((Bool) -> Void)?
    var onDrag: ((CGSize, Bool) -> Void)?

    var body: some View {
        WidgetBlockView(widget: widget, snapshot: snapshot)
            .overlay {
                ZStack {
                    if let failure {
                        WidgetFailureHatching(color: failure == .accessibilityRequired ? .red : .orange)
                            .clipShape(RoundedRectangle(cornerRadius: snapshot.style.radius ?? 0, style: .continuous))
                            .allowsHitTesting(false)
                    }
                }
            }
            .widgetDrag(isEditing: isEditing, revealed: revealed, highlight: highlight, hover: onHover, onDrag: onDrag)
    }
}

struct WidgetPlaceholder: View {
    let blocked: Bool
    let needsAccess: Bool
    let isEditing: Bool
    let revealed: Bool
    let highlight: WidgetHighlight
    let onHover: ((Bool) -> Void)?
    let onDrag: ((CGSize, Bool) -> Void)?

    var body: some View {
        Image(systemName: blocked || needsAccess ? "lock.fill" : "exclamationmark.triangle.fill")
            .font(.system(size: 12))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(WidgetFailureHatching(color: blocked ? .yellow : .red).background(.black.opacity(0.82)))
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .widgetDrag(isEditing: isEditing, revealed: revealed, highlight: highlight, hover: onHover, onDrag: onDrag)
    }
}

// Hidden styles skip data binding, so a label is safer than rendering
// an incomplete snapshot or inventing a value for an absent field.
struct HiddenBlockLabel: View {
    let id: String
    let highlight: WidgetHighlight
    let onHover: ((Bool) -> Void)?
    let onDrag: ((CGSize, Bool) -> Void)?

    var body: some View {
        Text(verbatim: id).font(.caption).lineLimit(1).foregroundStyle(.white)
            .padding(.leading, 5).padding(.trailing, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(.black, in: RoundedRectangle(cornerRadius: 5))
            .widgetDrag(isEditing: true, revealed: true, highlight: highlight, hover: onHover, onDrag: onDrag)
    }
}

private extension View {
    @ViewBuilder func widgetDrag(isEditing: Bool, revealed: Bool, highlight: WidgetHighlight,
                                 hover: ((Bool) -> Void)?, onDrag: ((CGSize, Bool) -> Void)?) -> some View {
        if isEditing {
            self.opacity(revealed ? 0.55 : 1)
            .overlay(alignment: .trailing) {
                if revealed {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .padding(3).background(.black.opacity(0.85), in: Capsule()).padding(.trailing, 2)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(highlight.color, style: StrokeStyle(lineWidth: highlight == .neutral ? 1 : 2,
                                                                      dash: highlight == .neutral ? [4, 3] : []))
                    .allowsHitTesting(false)
            }
            .onHover { hover?($0) }
            .simultaneousGesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { onDrag?($0.translation, false) }
                    .onEnded { onDrag?($0.translation, true) },
                isEnabled: true
            )
        } else { self }
    }
}
