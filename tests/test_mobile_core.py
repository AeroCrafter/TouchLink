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
        let output = TestOutput(events: events,
            usb: TransportChoice.select(wifi: true, usb: true).rawValue,
            wifi: TransportChoice.select(wifi: true, usb: false).rawValue,
            proof: AuthProof.make(token: "test-token", nonceHex: "00010203") ?? "invalid")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        print(String(data: try encoder.encode(output), encoding: .utf8)!)
    }
}
struct TestOutput: Encodable { let events: [InputEvent]; let usb: String; let wifi: String; let proof: String }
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
