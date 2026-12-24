// Sends key presses and pasted text to the app where a micro-app started, and copies its selection
// when Accessibility does not give it. Needs the Accessibility permission.
import AppKit
import Carbon
import CoreGraphics
import TingCore
import BobukSystem

@MainActor
protocol MicroAppKeyboardSending: AnyObject {
    /// Sends `action` to `target`, which must still be the app in front.
    func send(_ action: MicroAppKeyboardAction, to target: MicroAppTarget?) async throws
    /// Pastes `text` into `target` while a Ting panel keeps the keyboard, and puts the clipboard back.
    func pasteKeepingPanel(_ text: String, in target: MicroAppTarget?) async throws
}

extension MicroAppKeyboardSending {
    func pasteKeepingPanel(_ text: String, in target: MicroAppTarget?) async throws {
        try await send(.paste(text, keepOnClipboard: false), to: target)
    }
}

/// What the keyboard reads from macOS and posts to it; tests replace it and post nothing.
@MainActor
struct MicroAppKeyboardSystem {
    var isTrusted: () -> Bool = { AXIsProcessTrusted() }
    var isSecureInput: () -> Bool = { IsSecureEventInputEnabled() }
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var hasKeyWindow: () -> Bool = { NSApp.keyWindow != nil }
    /// Presses and releases a key; `pid` sends it to that process instead of the keyboard focus.
    var post: (_ keyCode: UInt16, _ flags: CGEventFlags, _ pid: pid_t?) -> Void = { keyCode, flags, pid in
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { continue }
            event.flags = flags
            if let pid { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
        }
    }
}

@MainActor
final class MicroAppKeyboard: MicroAppKeyboardSending {
    /// The app reads the clipboard when it handles ⌘V; the old clipboard comes back after this.
    static let pasteSettle: TimeInterval = 0.4
    /// The longest wait for ⌘C to fill the clipboard.
    static let copyWait: TimeInterval = 0.5
    /// The pause between two key presses of a `keys` step.
    static let keyPause: TimeInterval = 0.03
    /// The pause after the last key press, so the app is ready for the next step (a new tab
    /// focuses its address bar, a dialog opens).
    static let keySettle: TimeInterval = 0.15

    private let pasteboard: NSPasteboard
    private let gate: AppReplacementGate
    private let system: MicroAppKeyboardSystem

    init(pasteboard: NSPasteboard = .general, gate: AppReplacementGate = .shared, system: MicroAppKeyboardSystem? = nil) {
        self.pasteboard = pasteboard
        self.gate = gate
        self.system = system ?? MicroAppKeyboardSystem()
    }

    func send(_ action: MicroAppKeyboardAction, to target: MicroAppTarget?) async throws {
        try await ready(target)
        switch action {
        case .keys(let keys):
            for (index, key) in keys.enumerated() {
                if index > 0 { try await Task.sleep(nanoseconds: UInt64(Self.keyPause * 1_000_000_000)) }
                try post(key)
            }
            try await Task.sleep(nanoseconds: UInt64(Self.keySettle * 1_000_000_000))
        case .paste(let text, let keep):
            try await paste(text, keep: keep)
        }
    }

    /// ⌘V goes straight to `target`'s process instead of the keyboard focus, so a Ting panel can stay
    /// open with the keyboard: Ting's panels never activate Ting, and the app hands ⌘V to its own
    /// focused window.
    func pasteKeepingPanel(_ text: String, in target: MicroAppTarget?) async throws {
        guard let target, target.pid != ProcessInfo.processInfo.processIdentifier else {
            throw MicroAppInputError(message: "Ting was in front when Emojja opened, so there is no app to paste into.")
        }
        try requireAccess()
        try await gate.settle()
        guard system.frontmostPID() == target.pid else {
            throw MicroAppInputError(message: "\(target.name) is no longer in front, so Ting sent nothing to it.")
        }
        try await paste(text, keep: false, pid: target.pid)
    }

    /// `pid` sends ⌘V to that process; nil to the keyboard focus.
    private func paste(_ text: String, keep: Bool, pid: pid_t? = nil) async throws {
        // Before the clipboard changes: a paste that cannot happen leaves it alone.
        try gate.require(MicroAppInputError.restartRequired)
        let saved = keep ? nil : MicroAppPasteboardSnapshot(pasteboard)
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // Clipboard managers leave out text that Ting puts back right away.
        if !keep { item.setData(Data(), forType: MicroAppPasteboardSnapshot.transient) }
        pasteboard.writeObjects([item])
        let ours = pasteboard.changeCount
        do {
            try post(.combo(keyCode: KeyCodes.ansi["v"]!, modifiers: .command), to: pid)
        } catch {
            saved?.restore(to: pasteboard)
            throw error
        }
        guard let saved else { return }
        try? await Task.sleep(nanoseconds: UInt64(Self.pasteSettle * 1_000_000_000))
        // Something else copied in the meantime: that stays.
        if pasteboard.changeCount == ours { saved.restore(to: pasteboard) }
    }

    /// Presses ⌘V in `target` to paste what is on the clipboard now (a clipbawd item).
    func pressPaste(in target: MicroAppTarget?) async throws {
        try await ready(target)
        try post(.combo(keyCode: KeyCodes.ansi["v"]!, modifiers: .command))
    }

    /// The selected text of `target` by ⌘C, with the clipboard put back; `nil` when nothing was copied.
    /// clipbawd does not record this copy.
    func copySelection(from target: MicroAppTarget) async -> String? {
        guard (try? await ready(target)) != nil else { return nil }
        ClipboardQuiet.begin()
        defer { ClipboardQuiet.end() }
        let saved = MicroAppPasteboardSnapshot(pasteboard)
        let before = pasteboard.changeCount
        guard (try? post(.combo(keyCode: KeyCodes.ansi["c"]!, modifiers: .command))) != nil else { return nil }
        var text: String?
        let deadline = Date().addingTimeInterval(Self.copyWait)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
            guard pasteboard.changeCount != before else { continue }
            // The app clears the clipboard first, then writes it.
            try? await Task.sleep(nanoseconds: 30_000_000)
            text = pasteboard.string(forType: .string)
            break
        }
        if pasteboard.changeCount != before { saved.restore(to: pasteboard) }
        return text
    }

    /// Waits until `target` is in front with the keyboard: Ting's panels are gone. Throws when it
    /// is not, when Ting may not send keys or when a password field holds the keyboard.
    private func ready(_ target: MicroAppTarget?) async throws {
        guard let target, target.pid != ProcessInfo.processInfo.processIdentifier else {
            throw MicroAppInputError(message: "Ting was in front, so there is no app to send to.")
        }
        try requireAccess()
        try await gate.settle()
        // Ting's panels never activate Ting: once they are closed, the keyboard is back with the app.
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            if !system.hasKeyWindow(), system.frontmostPID() == target.pid { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard system.frontmostPID() == target.pid else {
            throw MicroAppInputError(message: "\(target.name) is no longer in front, so Ting sent nothing to it.")
        }
    }

    /// Ting may send keys now: it was not replaced, has the permission and no password field is active.
    private func requireAccess() throws {
        try MicroAppAccessibility.require(gate: gate, isTrusted: system.isTrusted())
        if system.isSecureInput() {
            throw MicroAppInputError(message: "A password field holds the keyboard (secure input), so Ting sent nothing.")
        }
    }

    /// Presses and releases one key with its modifiers. A letter, digit or sign is the key that
    /// types it in the ASCII-capable layout, so `cmd+s` is Save in Dvorak too. `pid` sends it to that
    /// process instead of the keyboard focus. Every key checks first that Ting was not replaced:
    /// macOS drops the events of a replaced Ting without an error (#137).
    private func post(_ key: Hotkey, to pid: pid_t? = nil) throws {
        try gate.require(MicroAppInputError.restartRequired)
        guard case .combo(var keyCode, let modifiers) = key else { return }
        if let name = KeyCodes.name(for: keyCode), name.count == 1, let local = KeyTranslator.keyCode(forLatin: name) { keyCode = local }
        var flags = CGEventFlags()
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        system.post(keyCode, flags, pid)
    }
}

/// Every item of the clipboard with the data of each of its types, to put back later.
struct MicroAppPasteboardSnapshot {
    static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    let items: [[(NSPasteboard.PasteboardType, Data)]]

    init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let objects = items.map { entries -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entries { item.setData(data, forType: type) }
            return item
        }
        // The old content is in the clipboard managers' history already.
        objects.first?.setData(Data(), forType: Self.transient)
        pasteboard.writeObjects(objects)
    }
}
