import ApplicationServices
import Foundation

/// In-process input relay for the Mac app. Posting events from the app itself
/// means macOS only needs to trust "TouchLink" once, instead of a hidden helper
/// process that System Settings users struggle to find.
final class InputRelay {
    private let port: UInt16
    private(set) var boundPort: UInt16?
    private var server: Int32 = -1
    private var thread: Thread?
    private var isDragging = false
    private var lastClickTime: TimeInterval = 0
    private var lastClickPoint = CGPoint.zero
    private var lastClickButton = ""
    private var lastClickCount: Int64 = 0
    private var handledEvents = 0
    private var eventCounts: [String: Int] = [:]
    private lazy var eventSource = CGEventSource(stateID: .hidSystemState)

    private let keyCodes: [String: CGKeyCode] = [
        "KeyA": 0, "KeyS": 1, "KeyD": 2, "KeyF": 3, "KeyH": 4, "KeyG": 5,
        "KeyZ": 6, "KeyX": 7, "KeyC": 8, "KeyV": 9, "KeyB": 11,
        "KeyQ": 12, "KeyW": 13, "KeyE": 14, "KeyR": 15, "KeyY": 16, "KeyT": 17,
        "Digit1": 18, "Digit2": 19, "Digit3": 20, "Digit4": 21, "Digit6": 22,
        "Digit5": 23, "Equal": 24, "Digit9": 25, "Digit7": 26, "Minus": 27,
        "Digit8": 28, "Digit0": 29, "BracketRight": 30, "KeyO": 31, "KeyU": 32,
        "BracketLeft": 33, "KeyI": 34, "KeyP": 35, "Enter": 36, "KeyL": 37,
        "KeyJ": 38, "Quote": 39, "KeyK": 40, "Semicolon": 41, "Backslash": 42,
        "Comma": 43, "Slash": 44, "KeyN": 45, "KeyM": 46, "Period": 47,
        "Tab": 48, "Space": 49, "Backquote": 50, "Backspace": 51, "Escape": 53,
        "NumpadEnter": 76, "F1": 122, "F2": 120, "F3": 99, "F4": 118,
        "F5": 96, "F6": 97, "F7": 98, "F8": 100, "F9": 101, "F10": 109,
        "F11": 103, "F12": 111, "Home": 115, "PageUp": 116, "Delete": 117,
        "End": 119, "PageDown": 121, "ArrowLeft": 123, "ArrowRight": 124,
        "ArrowDown": 125, "ArrowUp": 126,
    ]

    init(port: UInt16) { self.port = port }

    /// Binds a loopback port and starts accepting input. Returns the port.
    func start() -> UInt16? {
        guard server < 0 else { return nil }
        server = socket(AF_INET, SOCK_STREAM, 0)
        guard server >= 0 else { return nil }
        var reuse: Int32 = 1
        setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(server, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(server, 4) == 0 else { return nil }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getsockname(server, sockaddrPointer, &length)
            }
        }
        let thread = Thread { [weak self] in self?.acceptLoop() }
        thread.name = "input relay"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
        boundPort = UInt16(bigEndian: local.sin_port)
        return boundPort
    }

    private func acceptLoop() {
        while true {
            let client = accept(server, nil, nil)
            if client < 0 { continue }
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(client, &chunk, chunk.count)
                if count <= 0 { break }
                buffer.append(contentsOf: chunk[0..<count])
                while let newline = buffer.firstIndex(of: 10) {
                    let frame = buffer.prefix(upTo: newline)
                    buffer.removeSubrange(...newline)
                    guard let command = (try? JSONSerialization.jsonObject(with: Data(frame))) as? [String: Any] else {
                        send(["ok": false, "error": "输入格式不正确。"], to: client)
                        continue
                    }
                    send(handle(command), to: client)
                }
            }
            close(client)
        }
    }

    private func send(_ object: [String: Any], to descriptor: Int32) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        var frame = data
        frame.append(10)
        _ = frame.withUnsafeBytes { buffer in write(descriptor, buffer.baseAddress, buffer.count) }
    }

    private func cursorPosition() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// Bounds of all active displays. Synthetic relative movement is clamped to
    /// them so the cursor cannot wander into virtual off-screen space.
    private func activeDisplayBounds() -> CGRect {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &displays, &count) == .success, count > 0 else {
            return CGRect(x: 0, y: 0, width: 1512, height: 982)
        }
        var union = CGRect.null
        for index in 0..<Int(count) { union = union.union(CGDisplayBounds(displays[index])) }
        return union.isNull ? CGRect(x: 0, y: 0, width: 1512, height: 982) : union
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        let bounds = activeDisplayBounds()
        return CGPoint(x: min(max(point.x, bounds.minX + 0.5), bounds.maxX - 1.5),
                       y: min(max(point.y, bounds.minY + 0.5), bounds.maxY - 1.5))
    }

    private func mouse(_ type: CGEventType, at position: CGPoint, button: CGMouseButton, clickCount: Int64 = 1) {
        guard let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: clamped(position), mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: clickCount)
        event.post(tap: .cghidEventTap)
    }

    private func click(_ button: String) {
        let position = cursorPosition()
        let now = Date.timeIntervalSinceReferenceDate
        let distance = hypot(position.x - lastClickPoint.x, position.y - lastClickPoint.y)
        let count: Int64 = now - lastClickTime < 0.5 && distance < 6 && button == lastClickButton ? min(lastClickCount + 1, 2) : 1
        let mouseButton: CGMouseButton = button == "right" ? .right : .left
        mouse(button == "right" ? .rightMouseDown : .leftMouseDown, at: position, button: mouseButton, clickCount: count)
        mouse(button == "right" ? .rightMouseUp : .leftMouseUp, at: position, button: mouseButton, clickCount: count)
        lastClickTime = now
        lastClickPoint = position
        lastClickButton = button
        lastClickCount = count
    }

    private func enterText(_ text: String) {
        var chunk = ""
        func send(_ value: String) {
            let units = Array(value.utf16)
            guard !units.isEmpty else { return }
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: down) else { continue }
                units.withUnsafeBufferPointer { buffer in
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: buffer.baseAddress)
                }
                event.post(tap: .cghidEventTap)
            }
        }
        for character in text {
            if !chunk.isEmpty && chunk.utf16.count + String(character).utf16.count > 20 {
                send(chunk)
                chunk = ""
            }
            chunk.append(character)
        }
        send(chunk)
    }

    private func pressKey(code: CGKeyCode, modifiers: [String]) {
        var flags: CGEventFlags = []
        if modifiers.contains("shift") { flags.insert(.maskShift) }
        if modifiers.contains("control") { flags.insert(.maskControl) }
        if modifiers.contains("alt") { flags.insert(.maskAlternate) }
        if modifiers.contains("meta") { flags.insert(.maskCommand) }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }

    private func handle(_ command: [String: Any]) -> [String: Any] {
        guard let type = command["type"] as? String else { return ["ok": false, "error": "输入格式不正确。"] }
        if type == "status" {
            return ["accessibility": AXIsProcessTrusted(), "handledEvents": handledEvents, "eventCounts": eventCounts]
        }
        if type == "key", let code = command["code"] as? String, keyCodes[code] == nil {
            return ["ok": false, "error": "无法识别该按键。"]
        }
        guard AXIsProcessTrusted() else {
            return ["ok": false, "error": "请先在 Mac 的系统设置中允许 TouchLink 使用辅助功能。"]
        }
        handledEvents += 1
        eventCounts[type, default: 0] += 1
        switch type {
        case "move":
            guard let x = command["x"] as? Double, let y = command["y"] as? Double else { break }
            let current = cursorPosition()
            mouse(isDragging ? .leftMouseDragged : .mouseMoved,
                  at: clamped(CGPoint(x: current.x + x, y: current.y + y)), button: .left)
            return ["ok": true]
        case "scroll":
            guard let x = command["x"] as? Double, let y = command["y"] as? Double else { break }
            if let event = CGEvent(scrollWheelEvent2Source: eventSource, units: .pixel, wheelCount: 2,
                                   wheel1: Int32(y.rounded()), wheel2: Int32(x.rounded()), wheel3: 0) {
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                event.post(tap: .cghidEventTap)
            }
            return ["ok": true]
        case "click":
            guard let button = command["button"] as? String, ["left", "right"].contains(button) else { break }
            click(button)
            return ["ok": true]
        case "text":
            guard let text = command["text"] as? String else { break }
            enterText(text)
            return ["ok": true]
        case "key":
            guard let name = command["code"] as? String, let code = keyCodes[name],
                  let modifiers = command["modifiers"] as? [String] else { break }
            pressKey(code: code, modifiers: modifiers)
            return ["ok": true]
        case "drag_start":
            if !isDragging {
                mouse(.leftMouseDown, at: cursorPosition(), button: .left)
                isDragging = true
            }
            return ["ok": true]
        case "drag_end":
            if isDragging {
                mouse(.leftMouseUp, at: cursorPosition(), button: .left)
                isDragging = false
            }
            return ["ok": true]
        default:
            break
        }
        return ["ok": false, "error": "无法识别该操作。"]
    }
}
