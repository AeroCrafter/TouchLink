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

/// Full-screen trackpad surface. It never draws anything, so the screen stays
/// pure black while every touch is translated into pointer input.
final class TouchSurface: UIView {
    var emit: ((InputEvent) -> Void)?
    private var ids = [ObjectIdentifier: Int]()
    private var coordinates = [Int: CGPoint]()
    private var nextID = 0
    private var hold: DispatchWorkItem?
    private let lightFeedback = UIImpactFeedbackGenerator(style: .light)
    private let mediumFeedback = UIImpactFeedbackGenerator(style: .medium)
    private let softFeedback = UIImpactFeedbackGenerator(style: .soft)
    // A phone is much smaller than a Mac screen, so finger travel is amplified
    // to feel like the built-in Apple trackpad.
    private lazy var tracker = GestureTracker(scale: 2.4) { [weak self] event in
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
            (event.button == "right" ? mediumFeedback : lightFeedback).impactOccurred()
        case "drag_start":
            softFeedback.impactOccurred()
        default:
            break
        }
    }

    private var points: [InputPoint] {
        coordinates.map { InputPoint(id: $0.key, x: Double($0.value.x), y: Double($0.value.y)) }
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            nextID += 1
            ids[ObjectIdentifier(touch)] = nextID
            coordinates[nextID] = touch.location(in: self)
        }
        lightFeedback.prepare()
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
            if let id = ids[ObjectIdentifier(touch)] { coordinates[id] = touch.location(in: self) }
        }
        tracker.move(points)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        hold?.cancel()
        for touch in touches {
            if let id = ids.removeValue(forKey: ObjectIdentifier(touch)) { coordinates.removeValue(forKey: id) }
        }
        tracker.end(points, at: CACurrentMediaTime())
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        hold?.cancel(); tracker.cancel(); coordinates.removeAll(); ids.removeAll()
    }
}
