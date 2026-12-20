import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'mobile' / 'Shared' / 'InputCore.swift'
HARNESS = r'''
import Foundation
@main struct TestMain {
    static func main() throws {
        var events = [InputEvent]()
        let gesture = GestureTracker { events.append($0) }
        let one = InputPoint(id: 1, x: 0, y: 0)
        gesture.start([one], at: 0)
        gesture.move([InputPoint(id: 1, x: 12, y: 4)])
        gesture.end([], at: 0.2)
        gesture.start([one], at: 1)
        gesture.end([], at: 1.1)
        gesture.start([one], at: 2)
        gesture.start([one, InputPoint(id: 2, x: 10, y: 0)], at: 2.1)
        gesture.end([one], at: 2.2)
        gesture.end([], at: 2.3)
        gesture.start([one], at: 3)
        gesture.hold(at: 3.5)
        gesture.move([InputPoint(id: 1, x: 15, y: 0)])
        gesture.cancel()

        // Three-finger drag (MacBook "three finger drag" equivalent).
        var three = [InputEvent]()
        let g3 = GestureTracker { three.append($0) }
        let a = InputPoint(id: 1, x: 0, y: 0), b = InputPoint(id: 2, x: 10, y: 0), c = InputPoint(id: 3, x: 0, y: 10)
        g3.start([a, b, c], at: 10)
        g3.move([InputPoint(id: 1, x: 5, y: 5), InputPoint(id: 2, x: 15, y: 5), InputPoint(id: 3, x: 5, y: 15)], at: 10.02)
        g3.move([InputPoint(id: 1, x: 10, y: 10), InputPoint(id: 2, x: 20, y: 10), InputPoint(id: 3, x: 10, y: 20)], at: 10.04)
        g3.end([], at: 10.1)

        // Four-finger swipe (Mission Control / spaces shortcut).
        var four = [InputEvent]()
        let g4 = GestureTracker { four.append($0) }
        let f = [InputPoint(id: 1, x: 0, y: 0), InputPoint(id: 2, x: 10, y: 0),
                 InputPoint(id: 3, x: 0, y: 10), InputPoint(id: 4, x: 10, y: 10)]
        g4.start(f, at: 20)
        g4.move(f.map { InputPoint(id: $0.id, x: $0.x + 60, y: $0.y) }, at: 20.05)
        g4.end([], at: 20.2)

        // Pinch zoom.
        var pinch = [InputEvent]()
        let g5 = GestureTracker { pinch.append($0) }
        g5.start([InputPoint(id: 1, x: 0, y: 0), InputPoint(id: 2, x: 10, y: 0)], at: 30)
        g5.move([InputPoint(id: 1, x: 0, y: 0), InputPoint(id: 2, x: 60, y: 0)], at: 30.02)
        g5.end([one], at: 30.08)
        g5.end([], at: 30.1)

        // An inward pinch can finish before the 400 ms tap deadline too.
        let wide = [one, InputPoint(id: 2, x: 60, y: 0)]
        let narrow = [one, InputPoint(id: 2, x: 10, y: 0)]
        g5.start(wide, at: 31)
        g5.move(narrow, at: 31.05)
        g5.end([], at: 31.1)

        // Small finger jitter is still a tap, even on the same tracker.
        g5.start(narrow, at: 32)
        g5.move([one, InputPoint(id: 2, x: 14, y: 0)], at: 32.05)
        g5.end([], at: 32.1)

        let output = TestOutput(events: events, three: three, four: four, pinch: pinch,
            usb: TransportChoice.select(wifi: true, usb: true).rawValue,
            wifi: TransportChoice.select(wifi: true, usb: false).rawValue,
            proof: AuthProof.make(token: "test-token", nonceHex: "00010203") ?? "invalid")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        print(String(data: try encoder.encode(output), encoding: .utf8)!)
    }
}
struct TestOutput: Encodable { let events: [InputEvent]; let three: [InputEvent]; let four: [InputEvent]; let pinch: [InputEvent]; let usb: String; let wifi: String; let proof: String }
'''


class MobileCoreTest(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Requires Swift')
    def test_native_gestures_transport_priority_and_pairing_proof(self):
        self.assertTrue(SOURCE.exists(), 'Implement the iPhone and iPad input core')
        with tempfile.TemporaryDirectory() as directory:
            harness = Path(directory) / 'Harness.swift'
            executable = Path(directory) / 'mobile-test'
            harness.write_text(HARNESS)
            subprocess.run(['swiftc', str(SOURCE), str(harness), '-o', str(executable)], check=True, capture_output=True, text=True)
            result = json.loads(subprocess.check_output([str(executable)], text=True))
        self.assertEqual(result['three'], [
            {'type': 'drag_start'},
            {'type': 'move', 'x': 5, 'y': 5},
            {'type': 'move', 'x': 5, 'y': 5},
            {'type': 'drag_end'},
        ])
        self.assertEqual(result['four'], [
            {'type': 'key', 'code': 'ArrowRight', 'modifiers': ['control']},
        ])
        self.assertEqual(result['pinch'], [
            {'type': 'key', 'code': 'Equal', 'modifiers': ['meta']},
            {'type': 'key', 'code': 'Minus', 'modifiers': ['meta']},
            {'type': 'click', 'button': 'right'},
        ])
        self.assertEqual(result['usb'], 'usb')
        self.assertEqual(result['wifi'], 'wifi')
        self.assertEqual(result['events'], [
            {'type': 'move', 'x': 12, 'y': 4},
            {'type': 'click', 'button': 'left'},
            {'type': 'click', 'button': 'right'},
            {'type': 'drag_start'},
            {'type': 'move', 'x': 15, 'y': 0},
            {'type': 'drag_end'},
        ])
        import hashlib, hmac
        self.assertEqual(result['proof'], hmac.new(b'test-token', bytes.fromhex('00010203'), hashlib.sha256).hexdigest())


if __name__ == '__main__':
    unittest.main()
