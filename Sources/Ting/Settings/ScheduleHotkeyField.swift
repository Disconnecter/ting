import SwiftUI
import TingCore

struct ScheduleHotkeyField: View {
    let action: ScheduleShortcutAction
    @Environment(AppModel.self) private var model
    @State private var recording = HotkeyRecording()

    private var hotkey: Hotkey {
        ScheduleShortcutRules.shortcut(for: action, in: model.config.schedule)
    }

    private var defaultHotkey: Hotkey {
        ScheduleShortcutRules.defaultShortcut(for: action)
    }

    var body: some View {
        let isRecording = recording.isRecording
        let preview = isRecording ? recording.preview : ""
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    if isRecording {
                        recording.cancel()
                    } else {
                        recording.start(model: model, schedule: action)
                    }
                } label: {
                    HStack(spacing: 10) {
                        if isRecording {
                            Circle().fill(Color.tingAmber).frame(width: 7, height: 7)
                            Text(preview.isEmpty ? "Press a shortcut…" : preview)
                                .foregroundStyle(preview.isEmpty ? Color.tingMuted : Color.tingInk)
                        } else {
                            Text(hotkey.display)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 10)
                    .frame(width: 160)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                    .background(Color.tingInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isRecording ? Color.tingAmber : Color.tingInk.opacity(0.12),
                                      style: StrokeStyle(lineWidth: isRecording ? 1.5 : 1,
                                                         dash: isRecording ? [4, 3] : [])))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(action.title) shortcut")
                .accessibilityValue(isRecording ? (preview.isEmpty ? "Recording" : "Recording: \(preview)") : hotkey.display)
                .accessibilityHint(isRecording ? "Activate again to cancel recording." : "Activate to change the shortcut.")
                if hotkey != defaultHotkey, !isRecording {
                    Button("Reset") { model.resetScheduleShortcut(action) }
                        .accessibilityLabel("Reset the \(action.title.lowercased()) shortcut")
                }
            }
            .onDisappear { recording.cancel() }
            .onChange(of: hotkey) { recording.cancel() }

            if let warning = recording.warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Color.tingAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
