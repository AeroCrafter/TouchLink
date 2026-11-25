import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
HARNESS = r'''
import Foundation
final class MemoryTrustStore: TrustStore {
    var record: TrustedMac?
    func load() -> TrustedMac? { record }
    func save(_ value: TrustedMac) -> Bool { record = value; return true }
    func clear() { record = nil }
}
@main struct TestClient {
    static func wait(_ seconds: TimeInterval, until predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if predicate() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return predicate()
    }
    static func main() {
        let manager = ConnectionManager(trustStore: MemoryTrustStore(), deviceID: "automated-client")
        guard wait(15, until: { manager.needsPairing }) else { print("FAIL no discovery: \(manager.message)"); exit(1) }
        manager.pair(code: "12345678")
        guard wait(10, until: { manager.connection == .wifi }) else { print("FAIL wifi: \(manager.message)"); exit(1) }
        manager.sendInput(InputEvent(type: "click", button: "left"))
        manager.sendInput(InputEvent(type: "text", text: "Hello"))
        guard wait(15, until: { manager.connection == .usb }) else { print("FAIL usb: \(manager.message)"); exit(1) }
        manager.sendInput(InputEvent(type: "click", button: "right"))
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        print("PASS wifi pairing and automatic USB priority")
    }
}
'''


@unittest.skipUnless(shutil.which('swiftc') and sys.platform == 'darwin', 'Requires macOS Swift')
class MobileNetworkTest(unittest.TestCase):
    def test_swift_client_discovers_pairs_and_switches_to_usb(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            harness = root / 'Harness.swift'
            executable = root / 'test-client'
            output = root / 'events.jsonl'
            harness.write_text(HARNESS)
            try:
                subprocess.run(['swiftc', str(ROOT / 'mobile/Shared/InputCore.swift'),
                                str(ROOT / 'mobile/App/ConnectionManager.swift'), str(harness), '-o', str(executable)],
                               check=True, capture_output=True, text=True)
            except subprocess.CalledProcessError as error:
                self.fail('The client must support an isolated trust store: ' + error.stderr[:800])
            environment = {**os.environ, 'TOUCHLINK_TEST_DATA': str(root / 'fixture'), 'TOUCHLINK_TEST_EVENTS': str(output)}
            fixture = subprocess.Popen(['python3', '-u', str(ROOT / 'tests/mobile_fixture.py')],
                                       env=environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            try:
                self.assertEqual(fixture.stdout.readline().strip(), 'READY')
                # Give mDNS a moment to publish the fixture's service so the
                # client does not race against another TouchLink on the network
                # (for example the installed Mac app).
                time.sleep(2.0)
                result = subprocess.run([str(executable)], text=True, capture_output=True, timeout=35,
                                        env={**os.environ, 'TOUCHLINK_DEBUG': '1'})
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                events = [json.loads(line) for line in output.read_text().splitlines()]
                self.assertEqual(events, [
                    {'type': 'click', 'button': 'left'},
                    {'type': 'text', 'text': 'Hello'},
                    {'type': 'click', 'button': 'right'},
                ])
            finally:
                fixture.terminate()
                fixture.wait(timeout=5)
                fixture.stdout.close()
                fixture.stderr.close()


if __name__ == '__main__':
    unittest.main()
