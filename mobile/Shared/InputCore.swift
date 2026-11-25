import CryptoKit
import Foundation

struct InputEvent: Encodable, Equatable {
    let type: String
    var x: Double? = nil
    var y: Double? = nil
    var button: String? = nil
    var text: String? = nil
    var code: String? = nil
    var modifiers: [String]? = nil
}

struct InputPoint: Equatable {
    let id: Int
    let x: Double
    let y: Double
}

enum TransportChoice: String {
    case none, wifi, usb
    static func select(wifi: Bool, usb: Bool) -> TransportChoice {
        usb ? .usb : (wifi ? .wifi : .none)
    }
}

enum AuthProof {
    static func make(token: String, nonceHex: String) -> String? {
        guard nonceHex.count.isMultiple(of: 2), !nonceHex.isEmpty else { return nil }
        var bytes = [UInt8]()
        var index = nonceHex.startIndex
        while index < nonceHex.endIndex {
            let next = nonceHex.index(index, offsetBy: 2)
            guard let byte = UInt8(nonceHex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        let mac = HMAC<SHA256>.authenticationCode(for: Data(bytes), using: SymmetricKey(data: Data(token.utf8)))
        return mac.map { String(format: "%02x", $0) }.joined()
    }
}

final class GestureTracker {
    private let emit: (InputEvent) -> Void
    private let scale: Double
    private var points: [InputPoint] = []
    private var maximum = 0
    private var distance = 0.0
    private var started = 0.0
    private var dragging = false
    private var anchor = (x: 0.0, y: 0.0)
    private var lastMoveTime = 0.0
    private var scrollVelocity = (x: 0.0, y: 0.0)

    /// scale multiplies finger travel before it becomes pointer movement, so a
    /// short phone swipe can cross a large Mac display like a real trackpad.
    init(scale: Double = 1.0, emit: @escaping (InputEvent) -> Void) {
        self.scale = scale
        self.emit = emit
    }

    private func center(_ points: [InputPoint]) -> (x: Double, y: Double) {
        (points.reduce(0) { $0 + $1.x } / Double(points.count),
         points.reduce(0) { $0 + $1.y } / Double(points.count))
    }
    private func reset() {
        points = []; maximum = 0; distance = 0; started = 0; dragging = false; anchor = (0, 0)
        lastMoveTime = 0; scrollVelocity = (0, 0)
    }

    /// Two-finger movement currently in progress (used for inertial scrolling).
    var isScrolling: Bool { maximum >= 2 && !dragging && distance >= 6 }

    /// Last two-finger scroll velocity in trackpad points per second.
    func lastScrollVelocity() -> (x: Double, y: Double) { scrollVelocity }
    func start(_ newPoints: [InputPoint], at time: Double) {
        guard !newPoints.isEmpty else { return }
        if points.isEmpty { reset(); started = time }
        if dragging && newPoints.count > 1 { emit(InputEvent(type: "drag_end")); dragging = false }
        points = newPoints
        maximum = max(maximum, newPoints.count)
        anchor = center(newPoints)
    }
    func move(_ newPoints: [InputPoint], at time: Double = 0) {
        guard !points.isEmpty, !newPoints.isEmpty else { return }
        let next = center(newPoints)
        guard newPoints.count == points.count else { points = newPoints; anchor = next; return }
        let rawX = next.x - anchor.x
        let rawY = next.y - anchor.y

        // Velocity-based acceleration: quick swipes travel further, slow ones
        // stay precise — much closer to an Apple trackpad than a linear scale.
        var gain = scale
        if time > 0 && lastMoveTime > 0 {
            let dt = max(1.0 / 240.0, time - lastMoveTime)
            let speed = hypot(rawX, rawY) / dt
            gain *= 1.0 + min(0.6, speed / 1800.0 * 0.6)
            if newPoints.count == 2 {
                scrollVelocity = (gain * rawX / dt, gain * rawY / dt)
            }
        }
        let x = max(-200, min(200, (rawX * gain * 100.0).rounded() / 100.0))
        let y = max(-200, min(200, (rawY * gain * 100.0).rounded() / 100.0))
        distance += hypot(x, y)
        points = newPoints; anchor = next
        if time > 0 { lastMoveTime = time }
        guard x != 0 || y != 0 else { return }
        if newPoints.count == 1 && maximum == 1 { emit(InputEvent(type: "move", x: x, y: y)) }
        else if newPoints.count == 2 { emit(InputEvent(type: "scroll", x: x, y: y)) }
    }
    func hold(at time: Double) {
        if points.count == 1 && maximum == 1 && distance < 8 && time - started >= 0.4 && !dragging {
            dragging = true; emit(InputEvent(type: "drag_start"))
        }
    }
    func end(_ remaining: [InputPoint], at time: Double) {
        guard !points.isEmpty else { return }
        points = remaining
        if !remaining.isEmpty { anchor = center(remaining); return }
        if dragging { emit(InputEvent(type: "drag_end")) }
        else if distance < 8 && time - started < 0.4 {
            if maximum == 1 { emit(InputEvent(type: "click", button: "left")) }
            if maximum == 2 { emit(InputEvent(type: "click", button: "right")) }
        }
        reset()
    }
    func cancel() {
        if dragging { emit(InputEvent(type: "drag_end")) }
        reset()
    }
}
