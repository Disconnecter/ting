// The App Gallery card in the launcha style: the search, the micro-apps with their icons and state,
// and beside them what the selected one does, reads and needs.
import SwiftUI
import TingCore
import BobukUI

struct GalleryView: View {
    let controller: GalleryController

    var body: some View {
        ZStack(alignment: .top) {
            // A click beside the card closes the panel.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { controller.close() }
            GalleryCard(controller: controller, state: controller.state).padding(.top, 8)
        }
        .tingPanelTextScale()
    }
}

struct GalleryCard: View {
    let controller: GalleryController
    @Bindable var state: GalleryState
    @Environment(\.panelTextScale) private var scale

    private var footer: [ShortcutHint] {
        let status = state.selected.map(controller.status)
        var hints: [ShortcutHint] = []
        switch status {
        case .available?: hints.append(ShortcutHint("↩", "install"))
        case .installed?: hints.append(ShortcutHint("↩", "run"))
        default: if state.loadError != nil { hints.append(ShortcutHint("↩", "try again")) }
        }
        if status != nil { hints.append(ShortcutHint("⌘↩", "code")) }
        return hints + [ShortcutHint("esc", "close")]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if state.showHeader {
                HStack(spacing: 8) {
                    TingMark(size: 14)
                    MonoLabel("Ting  ·  app gallery", size: 10, tracking: 2).foregroundStyle(Color.tingAmber)
                    Spacer()
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 12)
            }
            PickerSearchField(text: $state.query, placeholder: "Search micro-apps",
                              accessibilityLabel: "Search the App Gallery", palette: TingPickerStyle.palette)
            content
            Rectangle().fill(Color.tingAmber.opacity(0.3)).frame(height: 1).padding(.top, 10)
            ShortcutFooter(footer, palette: TingPickerStyle.palette).padding(.top, 10)
        }
        .foregroundStyle(Color.tingInk)
        .padding(.horizontal, 20)
        .padding(.top, state.showHeader ? 20 : 18)
        .padding(.bottom, 16)
        .frame(width: GalleryController.cardWidth * scale)
        .pickerPanel(palette: TingPickerStyle.palette)
        .background {
            RoundedRectangle(cornerRadius: PickerMetrics.panelRadius, style: .continuous)
                .fill(Color.tingPanel)
                .windowShadowFollowsSize()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App Gallery")
    }

    @ViewBuilder private var content: some View {
        if let error = state.loadError {
            notice(error, color: .tingAmber)
        } else if state.gallery == nil {
            notice("Loading the gallery…", color: .tingMuted)
        } else if state.rows.isEmpty {
            notice("No micro-app matches “\(state.query)”.", color: .tingMuted)
        } else {
            HStack(alignment: .top, spacing: 0) {
                list.frame(width: 370 * scale)
                Rectangle().fill(Color.tingStroke.opacity(0.5)).frame(width: 0.75)
                if let listing = state.selected {
                    GalleryDetails(listing: listing, status: controller.status(listing),
                                   error: state.installErrors[listing.id])
                }
            }
            .frame(height: 340 * scale)
            .padding(.top, 8)
        }
    }

    private func notice(_ text: String, color: Color) -> some View {
        Text(text).scaledFont(size: 12).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            .accessibilityAddTraits(.updatesFrequently)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(state.rows.enumerated()), id: \.element.id) { index, listing in
                        GalleryRow(listing: listing, status: controller.status(listing), selected: index == state.selection)
                            .contentShape(Rectangle())
                            // The first click shows the details, the second one installs or runs.
                            .onTapGesture {
                                if state.selection == index { controller.submit() } else { state.selection = index }
                            }
                            .id(listing.id)
                    }
                }
                .padding(.vertical, 4)
                .padding(.trailing, 8)
            }
            .onChange(of: state.selection) { _, _ in
                if let listing = state.selected { proxy.scrollTo(listing.id) }
            }
        }
    }
}

private struct GalleryRow: View {
    let listing: MicroAppGallery.Listing
    let status: GalleryController.Status
    let selected: Bool
    @Environment(\.panelTextScale) private var scale

    private var state: String {
        switch status {
        case .available: ""
        case .installing: "installing…"
        case .installed: "installed"
        case .needs(let version): "Ting \(version)"
        }
    }

    var body: some View {
        PickerRow(selected: selected, palette: TingPickerStyle.palette) {
            HStack(spacing: PickerMetrics.columnSpacing) {
                MicroIconView(icon: listing.icon.flatMap(MicroIcon.init), size: 16).foregroundStyle(Color.tingAmber)
                    .frame(width: 24 * scale, height: 24 * scale)
                VStack(alignment: .leading, spacing: 1) {
                    Text(listing.title).scaledFont(size: 13, weight: .medium).lineLimit(1)
                    Text(listing.description).scaledFont(size: 10.5).foregroundStyle(Color.tingMuted)
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 8)
                Text(state).scaledFont(size: 10, design: .monospaced).foregroundStyle(Color.tingMuted).fixedSize()
            }
        }
        .opacity(isUnsupported ? 0.6 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var isUnsupported: Bool { if case .needs = status { true } else { false } }
}

private struct GalleryDetails: View {
    let listing: MicroAppGallery.Listing
    let status: GalleryController.Status
    let error: String?

    private var note: String {
        switch status {
        case .available: "↩ adds it to your micro-apps. Nothing runs yet: Ting shows the code on the first run and asks."
        case .installing: "Installing…"
        case .installed: "It is in your micro-apps. Find it in launcha, or press ↩ to run it now."
        case .needs(let version): "Needs Ting \(version) or newer."
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(listing.title).scaledFont(size: 15, weight: .semibold).accessibilityAddTraits(.isHeader)
                Text(listing.description).scaledFont(size: 12.5)
                section("Data", listing.dataAccess)
                section("Needs", listing.requirements)
                if let error {
                    Text(error).scaledFont(size: 11.5).foregroundStyle(Color.tingAmber).textSelection(.enabled)
                }
                Text(note).scaledFont(size: 11.5).foregroundStyle(Color.tingMuted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 16)
            .padding(.vertical, 8)
        }
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            MonoLabel(title, size: 9.5, tracking: 1.5).foregroundStyle(Color.tingAmber)
            Text(text).scaledFont(size: 11.5)
        }
    }
}
