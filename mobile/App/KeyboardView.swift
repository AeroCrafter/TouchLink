import SwiftUI
import UIKit

/// Controls the invisible keyboard sink: show raises the software keyboard,
/// hide dismisses it while the rest of the screen stays a trackpad.
final class KeyboardController: ObservableObject {
    @Published var visible: Bool
    weak var textView: RemoteTextView?

    init(visible: Bool) { self.visible = visible }

    func attach(_ view: RemoteTextView) {
        textView = view
        apply()
    }

    func toggle() {
        visible.toggle()
        UserDefaults.standard.set(visible, forKey: "touchlink.keyboardVisible")
        apply()
    }

    func apply() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let view = self.textView, view.window != nil else { return }
            if self.visible {
                view.setSoftwareKeyboardHidden(false)
                if !view.isFirstResponder { _ = view.becomeFirstResponder() }
            } else if view.isFirstResponder {
                // Stay first responder (hardware keyboards keep working) while
                // suppressing the on-screen keyboard.
                view.setSoftwareKeyboardHidden(true)
            }
        }
    }
}

/// Keyboard sink: an invisible text view that becomes first responder so the
/// on-screen keyboard (or a hardware keyboard) types straight into the Mac.
/// It sits behind the trackpad and never needs touches itself.
struct KeyboardView: UIViewRepresentable {
    @ObservedObject var controller: KeyboardController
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
        view.controller = controller
        controller.attach(view)
        return view
    }
    func updateUIView(_ view: RemoteTextView, context: Context) {
        view.emit = emit
        view.controller = controller
        controller.attach(view)
    }
}

final class RemoteTextView: UITextView, UITextViewDelegate {
    var emit: ((InputEvent) -> Void)?
    weak var controller: KeyboardController?
    private var blankInputView: UIView?

    /// Hide the software keyboard without dropping keyboard focus, so a Magic
    /// Keyboard or other hardware keyboard keeps typing into the Mac.
    func setSoftwareKeyboardHidden(_ hidden: Bool) {
        if hidden {
            if blankInputView == nil {
                let view = UIView(frame: .zero)
                view.backgroundColor = .clear
                blankInputView = view
            }
            inputView = blankInputView
        } else {
            inputView = nil
        }
        reloadInputViews()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        return accepted
    }

    func textViewDidChange(_ textView: UITextView) {
        // While the iOS input method is composing (e.g. Pinyin), keep the text
        // local. Hardware keyboards bypass this path entirely (raw key codes are
        // forwarded in pressesBegan), so on-screen IME typing still works as
        // committed text; for Mac-side candidates use an ABC keyboard.
        if markedTextRange != nil { return }
        guard !text.isEmpty else { return }
        let value = text ?? ""
        text = ""
        forward(value)
    }

    /// Send printable ASCII as real key events so the Mac's own input method
    /// (e.g. Pinyin) shows candidates on the Mac screen; non-ASCII text is sent
    /// directly.
    private func forward(_ value: String) {
        var pendingText = ""
        func flushText() {
            guard !pendingText.isEmpty else { return }
            emit?(InputEvent(type: "text", text: pendingText))
            pendingText = ""
        }
        for character in value {
            if character == "\n" {
                flushText()
                emit?(InputEvent(type: "key", code: "Enter", modifiers: []))
                continue
            }
            if let mapping = Self.characterMapping[character] {
                flushText()
                emit?(InputEvent(type: "key", code: mapping.code,
                                 modifiers: mapping.shift ? ["shift"] : []))
            } else {
                pendingText.append(character)
            }
        }
        flushText()
    }

    private static let characterMapping: [Character: (code: String, shift: Bool)] = {
        var map: [Character: (String, Bool)] = [:]
        for scalar in UnicodeScalar("a").value...UnicodeScalar("z").value {
            let letter = Character(UnicodeScalar(scalar)!)
            map[letter] = ("Key" + String(letter).uppercased(), false)
        }
        let digits = ["0": "Digit0", "1": "Digit1", "2": "Digit2", "3": "Digit3", "4": "Digit4",
                      "5": "Digit5", "6": "Digit6", "7": "Digit7", "8": "Digit8", "9": "Digit9"]
        for (character, code) in digits { map[Character(character)] = (code, false) }
        let plain: [Character: String] = [" ": "Space", "-": "Minus", "=": "Equal",
            "[": "BracketLeft", "]": "BracketRight", "\\": "Backslash", ";": "Semicolon",
            "'": "Quote", "`": "Backquote", ",": "Comma", ".": "Period", "/": "Slash"]
        for (character, code) in plain { map[character] = (code, false) }
        let shifted: [Character: String] = ["_": "Minus", "+": "Equal", "{": "BracketLeft",
            "}": "BracketRight", "|": "Backslash", ":": "Semicolon", "\"": "Quote",
            "~": "Backquote", "<": "Comma", ">": "Period", "?": "Slash",
            "!": "Digit1", "@": "Digit2", "#": "Digit3", "$": "Digit4", "%": "Digit5",
            "^": "Digit6", "&": "Digit7", "*": "Digit8", "(": "Digit9", ")": "Digit0"]
        for (character, code) in shifted { map[character] = (code, true) }
        return map
    }()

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
            guard let key = press.key, let code = Self.code(for: key.keyCode.rawValue) else {
                remaining.insert(press); continue
            }
            let flags = key.modifierFlags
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
