import SwiftUI
import UIKit

/// Keyboard sink for the iPad: an invisible text view that immediately becomes
/// first responder, so the iPad keyboard (on-screen or the Magic Keyboard)
/// types straight into the Mac.
struct KeyboardView: UIViewRepresentable {
    let emit: (InputEvent) -> Void
    func makeUIView(context: Context) -> RemoteTextView {
        let view = RemoteTextView()
        view.emit = emit
        view.backgroundColor = .clear
        view.textColor = .clear
        view.tintColor = .clear
        view.font = .systemFont(ofSize: 16)
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.keyboardAppearance = .dark
        view.delegate = view
        view.accessibilityIdentifier = "keyboard-input"
        view.accessibilityLabel = "键盘输入区，直接用 iPad 键盘打字"
        // Hide the iPad shortcut bar so the screen stays black.
        view.inputAssistantItem.leadingBarButtonGroups = []
        view.inputAssistantItem.trailingBarButtonGroups = []
        DispatchQueue.main.async { view.becomeFirstResponder() }
        return view
    }
    func updateUIView(_ view: RemoteTextView, context: Context) {
        view.emit = emit
        if view.window != nil && !view.isFirstResponder {
            DispatchQueue.main.async { view.becomeFirstResponder() }
        }
    }
}

final class RemoteTextView: UITextView, UITextViewDelegate {
    var emit: ((InputEvent) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        return accepted
    }

    func textViewDidChange(_ textView: UITextView) {
        guard markedTextRange == nil, !text.isEmpty else { return }
        let value = text ?? ""
        text = ""
        var scalars = Array(value.unicodeScalars)
        while !scalars.isEmpty {
            let chunk = String(String.UnicodeScalarView(scalars.prefix(500)))
            scalars.removeFirst(min(500, scalars.count))
            emit?(InputEvent(type: "text", text: chunk))
        }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText value: String) -> Bool {
        if value == "\n" && markedTextRange == nil {
            emit?(InputEvent(type: "key", code: "Enter", modifiers: []))
            return false
        }
        return true
    }

    override func deleteBackward() {
        if markedTextRange == nil && text.isEmpty {
            emit?(InputEvent(type: "key", code: "Backspace", modifiers: []))
        } else {
            super.deleteBackward()
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var remaining = Set<UIPress>()
        for press in presses {
            guard markedTextRange == nil, let key = press.key, let code = Self.code(for: key.keyCode.rawValue) else {
                remaining.insert(press); continue
            }
            let flags = key.modifierFlags
            let special = Self.specialCodes.contains(code) || code.hasPrefix("F")
            guard special || flags.contains(.command) || flags.contains(.control) else {
                remaining.insert(press); continue
            }
            var modifiers = [String]()
            if flags.contains(.shift) { modifiers.append("shift") }
            if flags.contains(.control) { modifiers.append("control") }
            if flags.contains(.alternate) { modifiers.append("alt") }
            if flags.contains(.command) { modifiers.append("meta") }
            emit?(InputEvent(type: "key", code: code, modifiers: modifiers))
        }
        if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
    }

    private static let specialCodes: Set<String> = ["Enter", "Escape", "Backspace", "Tab", "Delete", "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "Home", "End", "PageUp", "PageDown"]
    private static func code(for usage: Int) -> String? {
        if (4...29).contains(usage), let scalar = UnicodeScalar(65 + usage - 4) { return "Key" + String(Character(scalar)) }
        if (30...38).contains(usage) { return "Digit\(usage - 29)" }
        if usage == 39 { return "Digit0" }
        if (58...69).contains(usage) { return "F\(usage - 57)" }
        let mapping: [Int: String] = [
            40: "Enter", 41: "Escape", 42: "Backspace", 43: "Tab", 44: "Space", 45: "Minus", 46: "Equal",
            47: "BracketLeft", 48: "BracketRight", 49: "Backslash", 51: "Semicolon", 52: "Quote",
            53: "Backquote", 54: "Comma", 55: "Period", 56: "Slash", 74: "Home", 75: "PageUp",
            76: "Delete", 77: "End", 78: "PageDown", 79: "ArrowRight", 80: "ArrowLeft",
            81: "ArrowDown", 82: "ArrowUp", 88: "NumpadEnter"
        ]
        return mapping[usage]
    }
}
