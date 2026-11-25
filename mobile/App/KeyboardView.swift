import SwiftUI
import UIKit

/// Controls the invisible keyboard sink: show raises the software keyboard,
/// hide dismisses it while the rest of the screen stays a trackpad.
final class KeyboardController: ObservableObject {
    @Published var visible: Bool
    /// Text currently being composed by the input method (e.g. Pinyin).
    @Published var composing = ""
    /// Recently committed text, shown briefly so typing is visible.
    @Published var recent = ""
    private var clearRecent: DispatchWorkItem?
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

    func updateComposition(_ text: String) {
        DispatchQueue.main.async {
            if self.composing != text { self.composing = text }
        }
    }

    func noteCommitted(_ text: String) {
        guard !text.isEmpty else { return }
        clearRecent?.cancel()
        DispatchQueue.main.async {
            self.recent = String((self.recent + text).suffix(14))
            let work = DispatchWorkItem { [weak self] in self?.recent = "" }
            self.clearRecent = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
        }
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
        if markedTextRange != nil {
            // Chinese/Japanese input method is still composing: show the raw
            // Pinyin/composition text above the keyboard and wait for commit.
            controller?.updateComposition(text ?? "")
            return
        }
        controller?.updateComposition("")
        guard !text.isEmpty else { return }
        let value = text ?? ""
        text = ""
        controller?.noteCommitted(value)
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
