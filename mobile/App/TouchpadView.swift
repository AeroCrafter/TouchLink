import SwiftUI
import UIKit

struct TouchpadView: UIViewRepresentable {
    let emit: (InputEvent) -> Void
    func makeUIView(context: Context) -> TouchSurface {
        let view = TouchSurface()
        view.emit = emit
        return view
    }
    func updateUIView(_ view: TouchSurface, context: Context) { view.emit = emit }
}

/// Full-screen trackpad surface. It stays visually black except for subtle
/// touch dots/ripples that give the same "something is under my finger"
/// feedback a real trackpad has (iPad has no haptic engine).
final class TouchSurface: UIView {
    var emit: ((InputEvent) -> Void)?
    private var ids = [ObjectIdentifier: Int]()
    private var coordinates = [Int: CGPoint]()
    private var nextID = 0
    private var hold: DispatchWorkItem?
    private var touchDots: [Int: UIView] = [:]
    private var lastTouchCenter = CGPoint.zero
    private var inertiaTimer: Timer?
    private var inertiaVelocity = CGVector.zero

    private let lightFeedback = UIImpactFeedbackGenerator(style: .light)
    private let rigidFeedback = UIImpactFeedbackGenerator(style: .rigid)
    private let mediumFeedback = UIImpactFeedbackGenerator(style: .medium)
    private let softFeedback = UIImpactFeedbackGenerator(style: .soft)

    private lazy var tracker = GestureTracker(scale: 2.1) { [weak self] event in
        guard let self = self else { return }
        self.feedback(for: event)
        self.emit?(event)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityIdentifier = "trackpad"
        accessibilityLabel = "触控板，单指移动，双指滚动或轻点右键"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func feedback(for event: InputEvent) {
        switch event.type {
        case "click":
            if event.button == "right" {
                mediumFeedback.impactOccurred()
            } else {
                rigidFeedback.impactOccurred(intensity: 0.7)
            }
            showRipple(at: lastTouchCenter)
        case "drag_start":
            softFeedback.impactOccurred()
        default:
            break
        }
    }

    // MARK: Touch indicators

    private func dot(at point: CGPoint, id: Int) {
        let size: CGFloat = 38
        let view = UIView(frame: CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size))
        view.layer.cornerRadius = size / 2
        view.layer.borderWidth = 1
        view.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        view.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        view.isUserInteractionEnabled = false
        addSubview(view)
        touchDots[id] = view
    }

    private func moveDot(id: Int, to point: CGPoint) {
        guard let view = touchDots[id] else { return }
        view.center = point
    }

    private func removeDot(id: Int) {
        guard let view = touchDots.removeValue(forKey: id) else { return }
        UIView.animate(withDuration: 0.16, animations: { view.alpha = 0 }) { _ in view.removeFromSuperview() }
    }

    private func showRipple(at point: CGPoint) {
        guard point != .zero else { return }
        let size: CGFloat = 26
        let view = UIView(frame: CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size))
        view.layer.cornerRadius = size / 2
        view.layer.borderWidth = 1.5
        view.layer.borderColor = UIColor.white.withAlphaComponent(0.45).cgColor
        view.isUserInteractionEnabled = false
        addSubview(view)
        UIView.animate(withDuration: 0.38, animations: {
            view.transform = CGAffineTransform(scaleX: 2.1, y: 2.1)
            view.alpha = 0
        }) { _ in view.removeFromSuperview() }
    }

    // MARK: Inertial scrolling

    private func cancelInertia() {
        inertiaTimer?.invalidate()
        inertiaTimer = nil
        inertiaVelocity = .zero
    }

    private func startInertia(x: Double, y: Double) {
        cancelInertia()
        inertiaVelocity = CGVector(dx: x, dy: y)
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            let stepX = self.inertiaVelocity.dx / 60.0
            let stepY = self.inertiaVelocity.dy / 60.0
            let x = max(-200, min(200, stepX.rounded()))
            let y = max(-200, min(200, stepY.rounded()))
            if abs(x) < 0.5 && abs(y) < 0.5 {
                timer.invalidate()
                self.inertiaTimer = nil
                return
            }
            self.emit?(InputEvent(type: "scroll", x: x, y: y))
            self.inertiaVelocity = CGVector(dx: self.inertiaVelocity.dx * 0.92, dy: self.inertiaVelocity.dy * 0.92)
        }
        RunLoop.main.add(timer, forMode: .common)
        inertiaTimer = timer
    }

    private var points: [InputPoint] {
        coordinates.map { InputPoint(id: $0.key, x: Double($0.value.x), y: Double($0.value.y)) }
    }
    private func updateCenter() {
        guard !coordinates.isEmpty else { return }
        let sum = coordinates.values.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        lastTouchCenter = CGPoint(x: sum.x / CGFloat(coordinates.count), y: sum.y / CGFloat(coordinates.count))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelInertia()
        for touch in touches {
            nextID += 1
            ids[ObjectIdentifier(touch)] = nextID
            let location = touch.location(in: self)
            coordinates[nextID] = location
            dot(at: location, id: nextID)
        }
        updateCenter()
        rigidFeedback.prepare()
        tracker.start(points, at: CACurrentMediaTime())
        hold?.cancel()
        if coordinates.count == 1 {
            let work = DispatchWorkItem { [weak self] in self?.tracker.hold(at: CACurrentMediaTime()) }
            hold = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.44, execute: work)
        }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if let id = ids[ObjectIdentifier(touch)] {
                let location = touch.location(in: self)
                coordinates[id] = location
                moveDot(id: id, to: location)
            }
        }
        updateCenter()
        tracker.move(points, at: CACurrentMediaTime())
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        hold?.cancel()
        let wasScrolling = tracker.isScrolling
        let velocity = tracker.lastScrollVelocity()
        for touch in touches {
            if let id = ids.removeValue(forKey: ObjectIdentifier(touch)) {
                coordinates.removeValue(forKey: id)
                removeDot(id: id)
            }
        }
        tracker.end(points, at: CACurrentMediaTime())
        if wasScrolling, hypot(velocity.x, velocity.y) > 180 {
            startInertia(x: velocity.x, y: velocity.y)
        }
        updateCenter()
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        hold?.cancel(); cancelInertia(); tracker.cancel(); coordinates.removeAll(); ids.removeAll()
        for (id, _) in touchDots { removeDot(id: id) }
    }
}
