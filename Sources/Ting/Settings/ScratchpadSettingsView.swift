// Settings › Scratchpad: the hotkey, the font, the size, the scheme and the padding of the page, and its file.
import AppKit
import SwiftUI
import TingCore

struct ScratchpadSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var families: [String] = []

    private var settings: ScratchpadSettings { model.config.scratchpad }

    /// The installed families, and the chosen one also when it is not installed.
    private var familyOptions: [String] {
        guard let chosen = settings.fontFamily, !families.contains(chosen) else { return families }
        return [chosen] + families
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Hotkey") { ScratchpadHotkeyField() }
                Text("Shows and hides the window. Esc and ⌘W hide it too. Text is saved while you type.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { SettingsSectionTitle("Scratchpad") }
            .id("scratchpad")

            Section {
                Picker("Font", selection: Binding(
                    get: { settings.fontFamily ?? "" },
                    set: { family in model.update { $0.scratchpad.fontFamily = family.isEmpty ? nil : family } }
                )) {
                    Text("System Font").tag("")
                    Divider()
                    ForEach(familyOptions, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                LabeledContent("Size") {
                    HStack(spacing: 6) {
                        TextField("Size", value: Binding(get: { settings.fontSize }, set: setSize),
                                  format: .number.precision(.fractionLength(0...2)))
                            .labelsHidden().textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing).frame(width: 72)
                        Text("pt").foregroundStyle(.secondary)
                        Stepper("Size") {
                            setSize(ScratchpadSettings.steppedSize(settings.fontSize, up: true))
                        } onDecrement: {
                            setSize(ScratchpadSettings.steppedSize(settings.fontSize, up: false))
                        }
                        .labelsHidden()
                    }
                }
                Picker("Scheme", selection: model.binding(\.scratchpad.scheme)) {
                    ForEach(ScratchpadScheme.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Padding") {
                    HStack(spacing: 6) {
                        Picker("Padding", selection: Binding(
                            get: { settings.padding != nil },
                            set: { isFixed in model.update { $0.scratchpad.padding = isFixed ? $0.scratchpad.padding ?? ScratchpadSettings.suggestedPadding : nil } }
                        )) {
                            Text("Automatic").tag(false)
                            Text("Fixed").tag(true)
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                        if let padding = settings.padding {
                            TextField("Padding", value: Binding(get: { padding }, set: setPadding),
                                      format: .number.precision(.fractionLength(0)))
                                .labelsHidden().textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing).frame(width: 72)
                            Text("pt").foregroundStyle(.secondary)
                            Stepper("Padding", value: Binding(get: { padding }, set: setPadding),
                                    in: ScratchpadSettings.paddingRange)
                                .labelsHidden()
                        }
                    }
                }
                Text(settings.padding == nil
                     ? "Automatic padding grows at the sides with the window and keeps lines at about 70 characters."
                     : "Fixed padding is the same on all sides at any window size, and lines fill the window.")
                    .font(.caption).foregroundStyle(.secondary)
                ScratchpadPreview(settings: settings)
                Text("In the window ⌘+ and ⌘− change the size and ⌘0 resets it. Auto follows Ting's appearance, Reverse is its opposite.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { SettingsSectionTitle("Page") }

            Section {
                LabeledContent("Notes") {
                    Text(verbatim: (model.scratchpad.file.url.path as NSString).abbreviatingWithTildeInPath)
                        .textSelection(.enabled)
                }
                HStack {
                    Button("Open Scratchpad") { model.openScratchpad() }
                    Button("Show in Finder") { model.revealScratchpad() }
                }
            } header: { SettingsSectionTitle("File") }
        }
        .tingSettingsForm()
        .task {
            families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }

    private func setSize(_ size: Double) {
        guard let size = ScratchpadSettings.validSize(size), size != settings.fontSize else { return }
        model.update { $0.scratchpad.fontSize = size }
    }

    private func setPadding(_ padding: Double) {
        guard let padding = ScratchpadSettings.validPadding(padding.rounded()), padding != settings.padding else { return }
        model.update { $0.scratchpad.padding = padding }
    }
}

/// A line as the page draws it.
private struct ScratchpadPreview: View {
    let settings: ScratchpadSettings
    @Environment(AppModel.self) private var model

    var body: some View {
        let palette = ScratchpadPalette(scheme: settings.scheme, theme: model.theme)
        // A very large size still previews as a line, not as one letter.
        let size = min(settings.fontSize, 30)
        HStack(spacing: 1) {
            Text("Buy milk, call the plumber.")
                .font(Font(ScratchpadSettings.font(family: settings.fontFamily, size: size)))
                .foregroundStyle(Color(nsColor: palette.text))
                .lineLimit(1).minimumScaleFactor(0.5)
            Rectangle().fill(Color(nsColor: palette.caret)).frame(width: 1.5, height: size * 1.25)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: palette.background)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.3), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}
