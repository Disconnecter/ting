// The SwiftUI look of a block, shared by the resident's desktop panels and Ting's own panels
// (Selecta rows, Launcha previews), so a widget looks the same everywhere.
import SwiftUI
import TingCore
import TingWidga

extension Color {
    init(widgetHex hex: String) {
        let rgb = RGB(hex: String(hex.prefix(7))) ?? RGB(hex: 0xffffff)
        let alpha = hex.count == 9 ? Double(UInt8(hex.suffix(2), radix: 16) ?? 255) / 255 : 1
        self.init(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: alpha)
    }
}

private struct Typography {
    var name: String?
    var size: Double = 13
    var weight: WidgetDefinition.View.Weight = .regular

    var font: Font {
        let face = name.map { Font.custom($0, fixedSize: size) } ?? .system(size: size)
        switch weight {
        case .regular: return face
        case .medium: return face.weight(.medium)
        case .semibold: return face.weight(.semibold)
        case .bold: return face.weight(.bold)
        }
    }
}

/// A bound block: its view, styles and rules applied to one snapshot.
public struct WidgetBlockView: View {
    let widget: WidgetDefinition
    let snapshot: WidgetSnapshot

    public init(widget: WidgetDefinition, snapshot: WidgetSnapshot) {
        self.widget = widget
        self.snapshot = snapshot
    }

    public var body: some View {
        WidgetNode(node: widget.view, snapshot: snapshot, inherited: Typography(), root: widget, inheritedColor: .white)
    }
}

private struct WidgetNode: View {
    let node: WidgetDefinition.View
    let snapshot: WidgetSnapshot
    let inherited: Typography
    let root: WidgetDefinition?
    let inheritedColor: Color

    private var foreground: Color {
        snapshot.style.foreground.map(Color.init(widgetHex:)) ?? inheritedColor
    }

    private var typography: Typography {
        Typography(name: snapshot.style.font ?? inherited.name, size: snapshot.style.fontSize ?? inherited.size,
                   weight: snapshot.style.fontWeight ?? inherited.weight)
    }

    private func items(_ views: [WidgetDefinition.View]) -> some View {
        ForEach(views.indices, id: \.self) { i in
            if !snapshot.children[i].style.hidden {
                WidgetNode(node: views[i], snapshot: snapshot.children[i], inherited: typography, root: nil, inheritedColor: foreground)
                    .layoutPriority(views[i].content == .spacer ? -1 : 0)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch node.content {
        case .text: Text(verbatim: snapshot.text ?? "")
        case .icon(let name): Image(systemName: name)
        case .spacer: Spacer(minLength: 0)
        case .group(.horizontal, let views):
            HStack(spacing: node.gap ?? 0) { items(views) }
        case .group(.vertical, let views):
            VStack(alignment: .leading, spacing: node.gap ?? 0) { items(views) }
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: snapshot.style.radius ?? 0, style: .continuous)
        let style = snapshot.style
        let (width, height) = style.dimensions(for: root)
        content
            .font(typography.font)
            .foregroundStyle(foreground)
            .padding(.vertical, style.verticalPadding ?? 0)
            .padding(.horizontal, style.horizontalPadding ?? 0)
            .frame(width: width.map { CGFloat($0) }, height: height.map { CGFloat($0) }, alignment: root == nil ? .center : .leading)
            .frame(minWidth: root?.width.minimum.map { CGFloat($0) }, maxWidth: root?.width.maximum.map { CGFloat($0) },
                   minHeight: root?.height.minimum.map { CGFloat($0) }, maxHeight: root?.height.maximum.map { CGFloat($0) }, alignment: .leading)
            .background(snapshot.style.background.map(Color.init(widgetHex:)) ?? .clear)
            .clipShape(shape)
            .overlay {
                if let border = style.border {
                    shape.strokeBorder(Color(widgetHex: border), lineWidth: style.borderWidth ?? 1)
                }
            }
            .opacity(snapshot.style.opacity ?? 1)
    }
}

/// Diagonal lines over a block whose source failed.
public struct WidgetFailureHatching: View {
    let color: Color

    public init(color: Color) { self.color = color }

    public var body: some View {
        Canvas { context, size in
            var lines = Path()
            let step: CGFloat = 9
            var start = -size.height
            while start < size.width {
                lines.move(to: CGPoint(x: start, y: 0))
                lines.addLine(to: CGPoint(x: start + size.height, y: size.height))
                start += step
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color.opacity(0.06)))
            context.stroke(lines, with: .color(color.opacity(0.38)), lineWidth: 1.5)
        }
    }
}
