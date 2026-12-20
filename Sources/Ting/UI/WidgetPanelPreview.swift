// A widget drawn inside a Ting panel (a Selecta row, a Launcha preview) with the resident's own
// block renderer. It only reads data Ting already holds; it never asks the resident.
import BobukUI
import SwiftUI
import TingWidga
import TingWidgaUI

struct WidgetPanelPreview: View {
    let row: WidgetPanelRow
    /// The tallest the preview may be; a larger widget is scaled down.
    let maxHeight: CGFloat

    var body: some View {
        WidgetPanelFit(maxHeight: maxHeight) {
            if row.vertical {
                VStack(alignment: .leading, spacing: row.gap) { blocks }
            } else {
                HStack(spacing: row.gap) { blocks }
            }
        }
    }

    private var blocks: some View {
        ForEach(row.blocks) { block in
            if let snapshot = block.snapshot {
                if !snapshot.style.hidden {
                    WidgetBlockView(widget: block.definition, snapshot: snapshot)
                }
            } else if block.tooLarge {
                note("Too much data for the panel", color: .tingMuted)
            } else if let failure = block.failure {
                note(failure.failureDetail ?? "The source failed.", color: .orange)
            } else {
                // Waiting for the first record: a gray block of the declared size, no spinner.
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.tingMuted.opacity(0.25))
                    .frame(width: CGFloat(block.definition.width.points ?? 60),
                           height: CGFloat(block.definition.height.points ?? 18))
            }
        }
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(color).lineLimit(1)
    }
}

/// Fits content into the available width and `maxHeight`: scaled down to at most 0.6, then cut
/// on the right. Never enlarged.
struct WidgetPanelFit<Content: View>: View {
    static var minimumScale: CGFloat { 0.6 }
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var natural = CGSize.zero

    static func scale(natural: CGSize, width: CGFloat, maxHeight: CGFloat) -> CGFloat {
        guard natural.width > 0, natural.height > 0 else { return 1 }
        return max(minimumScale, min(1, width / natural.width, maxHeight / natural.height))
    }

    var body: some View {
        GeometryReader { proxy in
            let scale = Self.scale(natural: natural, width: proxy.size.width, maxHeight: maxHeight)
            content
                .fixedSize()
                .background(GeometryReader { inner in
                    Color.clear.preference(key: NaturalSizeKey.self, value: inner.size)
                })
                .scaleEffect(scale, anchor: .leading)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
        }
        .frame(height: min(maxHeight, natural.height * Self.scale(natural: natural, width: .infinity, maxHeight: maxHeight)))
        .clipped()
        .onPreferenceChange(NaturalSizeKey.self) { natural = $0 }
        .accessibilityElement(children: .combine)
    }
}

private struct NaturalSizeKey: PreferenceKey {
    static var defaultValue: CGSize { .zero }
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}
