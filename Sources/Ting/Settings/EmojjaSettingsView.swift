// Settings › Emojja: the hotkey and the skin tone of the emoji and symbols picker.
import SwiftUI
import TingCore

struct EmojjaSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                LabeledContent("Hotkey") { EmojjaHotkeyField() }
                Picker("Skin tone", selection: model.binding(\.emojja.skinTone)) {
                    ForEach(EmojjaSkinTone.allCases, id: \.self) { tone in
                        Text("\(EmojjaCatalog.shared.item("👋")?.character(tone: tone) ?? "")  \(tone.title)").tag(tone)
                    }
                }
                Text("For emoji of people and hands.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { SettingsSectionTitle("Emojja") }
            .id("emojja")
        }
        .tingSettingsForm()
    }
}
