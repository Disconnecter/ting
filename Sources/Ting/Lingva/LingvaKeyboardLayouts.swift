// The keyboard layouts enabled in System Settings, as key maps for LingvaLayoutFix.
import Carbon
import TingCore

@MainActor
enum LingvaKeyboardLayouts {
    /// Read again when the panel opens: layouts are rarely added, and reading them is cheap.
    private(set) static var enabled: [LingvaKeymap] = []

    static func reload() { enabled = read() }

    /// Unmodified, Shift, Option, Shift-Option (Carbon modifier bits shifted right by 8).
    private static let modifierStates: [UInt8] = [0, 2, 8, 10]

    private static func read() -> [LingvaKeymap] {
        let filter = [kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
                      kTISPropertyInputSourceIsSelectCapable as String: true] as CFDictionary
        guard let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        var seen = Set<String>()
        return sources.compactMap { source -> LingvaKeymap? in
            guard let id = string(source, kTISPropertyInputSourceID), seen.insert(id).inserted,
                  let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
            let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
            guard let bytes = CFDataGetBytePtr(data) else { return nil }
            let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            var keys: [(LingvaKeymap.Key, Character)] = []
            for modifiers in modifierStates {
                // Key codes 0-50 are the character keys of the main block (ANSI and ISO).
                for code in UInt16(0)...50 {
                    guard let character = translate(layout, code: code, modifiers: modifiers) else { continue }
                    keys.append((LingvaKeymap.Key(code: code, modifiers: modifiers), character))
                }
            }
            return keys.isEmpty ? nil : LingvaKeymap(id: id, keys: keys)
        }
    }

    private static func translate(_ layout: UnsafePointer<UCKeyboardLayout>, code: UInt16, modifiers: UInt8) -> Character? {
        var dead: UInt32 = 0
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), UInt32(modifiers), UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, buffer.count, &length, &buffer)
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: buffer, count: length)
        guard text.count == 1, let character = text.first,
              !character.isWhitespace, !character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { return nil }
        return character
    }

    private static func string(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }
}
