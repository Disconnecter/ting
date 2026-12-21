// The text field of the panel: a plain NSTextField (any layout, input methods, editing), from which
// only ↑ ↓ ⌘↑ ⌘↓ ↩ ⌥↩ ⇥ and Esc are taken, never while an input method composes.
import AppKit
import BobukUI
import SwiftUI

struct LingvaInputField: NSViewRepresentable {
    @Binding var text: String
    var palette: PickerPalette
    /// Changing it focuses the field and selects its text.
    var focusToken: Int
    var onMove: (Int) -> Void
    /// ⌘↑ -1, ⌘↓ 1.
    var onScroll: (Int) -> Void
    var onReturn: () -> Void
    var onOptionReturn: () -> Void
    var onTab: () -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 16)
        field.placeholderString = "Type to translate"
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.allowsEditingTextAttributes = false
        field.importsGraphics = false
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Text to translate")
        field.setAccessibilityHelp("Up and down arrows choose a language. Return pastes into the previously active app, Command-Return copies, Tab takes the correction.")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        field.textColor = palette.text
        let composing = (field.currentEditor() as? NSTextView)?.hasMarkedText() == true
        if !composing, field.stringValue != text { field.stringValue = text }
        guard context.coordinator.focusToken != focusToken else { return }
        context.coordinator.focusToken = focusToken
        DispatchQueue.main.async {
            guard let window = field.window else { return }
            window.makeFirstResponder(field)
            (field.currentEditor() as? NSTextView)?.selectAll(nil)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LingvaInputField
        var focusToken: Int?

        init(_ parent: LingvaInputField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
            if parent.text != field.stringValue { parent.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.moveToBeginningOfDocument(_:)): parent.onScroll(-1)
            case #selector(NSResponder.moveToEndOfDocument(_:)): parent.onScroll(1)
            case #selector(NSResponder.insertNewline(_:)): parent.onReturn()
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): parent.onOptionReturn()
            case #selector(NSResponder.insertTab(_:)): parent.onTab()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}
