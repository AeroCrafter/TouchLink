import importlib.util
import json
from pathlib import Path
import threading
import time
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
MODULE_PATH = ROOT / "server.py"
if MODULE_PATH.exists():
    spec = importlib.util.spec_from_file_location("touchlink_server", MODULE_PATH)
    server = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(server)
else:
    server = None


class RecordingController:
    def __init__(self):
        self.events = []

    def status(self):
        return {"accessibility": True}

    def dispatch(self, event):
        self.events.append(event)
        return {"ok": True}


class ServerExistsTest(unittest.TestCase):
    def test_server_is_available(self):
        self.assertIsNotNone(server, "Implement the local remote-control server")


@unittest.skipUnless(server, "Server has not been implemented yet")
class BusyPortTest(unittest.TestCase):
    def test_busy_port_raises_oserror(self):
        first = server.create_server("127.0.0.1", 0, "12345678", RecordingController())
        try:
            with self.assertRaises(OSError):
                server.create_server("127.0.0.1", first.server_port, "12345678", RecordingController())
        finally:
            first.server_close()


@unittest.skipUnless(server, "Server has not been implemented yet")
class ServerIntegrationTest(unittest.TestCase):
    def setUp(self):
        self.controller = RecordingController()
        self.httpd = server.create_server("127.0.0.1", 0, "12345678", self.controller)
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        self.base = f"http://127.0.0.1:{self.httpd.server_port}"

    def tearDown(self):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join()

    def request(self, path, data=None, token=None, content_type="application/json"):
        headers = {}
        body = None
        if data is not None:
            body = json.dumps(data).encode()
            headers["Content-Type"] = content_type
        if token:
            headers["Authorization"] = f"Bearer {token}"
        request = Request(self.base + path, data=body, headers=headers)
        try:
            with urlopen(request, timeout=3) as response:
                return response.status, json.load(response)
        except HTTPError as error:
            return error.code, json.load(error)

    def pair(self):
        status, result = self.request("/api/pair", {"code": "12345678"})
        self.assertEqual(status, 200)
        return result["token"]

    def test_home_page_serves_the_control_interface(self):
        try:
            response = urlopen(self.base + "/", timeout=3)
        except HTTPError as error:
            response = error
        with response:
            self.assertEqual(response.status, 200, "The control interface must be served")
            self.assertIn("text/html", response.headers["Content-Type"])
            self.assertIn("触控板", response.read().decode())

    def test_requires_pairing_before_accepting_control(self):
        status, _ = self.request("/api/events", {"events": [{"type": "click", "button": "left"}]})
        self.assertEqual(status, 401)
        self.assertEqual(self.controller.events, [])

    def test_valid_pairing_can_send_touchpad_and_keyboard_events_in_order(self):
        token = self.pair()
        events = [
            {"type": "move", "x": 12, "y": -5},
            {"type": "scroll", "x": 0, "y": 4},
            {"type": "click", "button": "right"},
            {"type": "text", "text": "你好, iPad"},
            {"type": "key", "code": "KeyC", "modifiers": ["meta"]},
        ]
        status, result = self.request("/api/events", {"events": events}, token)
        self.assertEqual(status, 200)
        self.assertTrue(result["ok"])
        self.assertEqual(self.controller.events, events)

    def test_invalid_batch_is_rejected_without_sending_any_events(self):
        token = self.pair()
        events = [{"type": "click", "button": "left"}, {"type": "move", "x": 100000, "y": 0}]
        status, _ = self.request("/api/events", {"events": events}, token)
        self.assertEqual(status, 400)
        self.assertEqual(self.controller.events, [])

    def test_wrong_pairing_code_cannot_control_the_computer(self):
        status, _ = self.request("/api/pair", {"code": "00000000"})
        self.assertEqual(status, 401)
        self.assertEqual(self.controller.events, [])

    def test_pairing_attempts_are_rate_limited(self):
        for _ in range(5):
            status, _ = self.request("/api/pair", {"code": "00000000"})
            self.assertEqual(status, 401)
        status, _ = self.request("/api/pair", {"code": "12345678"})
        self.assertEqual(status, 429)

    def test_rejects_non_json_pairing_requests(self):
        status, _ = self.request("/api/pair", {"code": "12345678"}, content_type="text/plain")
        self.assertEqual(status, 415)

    def test_disconnect_invalidates_the_device_token(self):
        token = self.pair()
        status, _ = self.request("/api/disconnect", {}, token)
        self.assertEqual(status, 200, "A device must be able to revoke its session")
        status, _ = self.request("/api/events", {"events": [{"type": "click", "button": "left"}]}, token)
        self.assertEqual(status, 401)
        self.assertEqual(self.controller.events, [])

    def test_bad_pairing_input_is_rejected_without_crashing(self):
        try:
            status, _ = self.request("/api/pair", {"code": "你好"})
        except Exception as error:
            self.fail(f"Invalid pairing input must receive a response: {error}")
        self.assertEqual(status, 401)

    def test_excessively_large_numeric_input_is_rejected(self):
        try:
            accepted = server.valid_event({"type": "move", "x": 10**400, "y": 0})
        except Exception as error:
            self.fail(f"Large coordinates must be rejected safely: {error}")
        self.assertFalse(accepted)

    def test_rejects_invalid_unicode_in_text(self):
        self.assertFalse(server.valid_event({"type": "text", "text": "\ud800"}))

    def test_devices_cannot_interrupt_each_others_drag(self):
        first, second = self.pair(), self.pair()
        self.assertNotEqual(first, second)
        status, _ = self.request("/api/events", {"events": [{"type": "drag_start"}]}, first)
        self.assertEqual(status, 200)
        status, _ = self.request("/api/events", {"events": [{"type": "move", "x": 4, "y": 2}]}, second)
        self.assertEqual(status, 409)
        status, _ = self.request("/api/disconnect", {}, first)
        self.assertEqual(status, 200)
        self.assertEqual(self.controller.events, [{"type": "drag_start"}, {"type": "drag_end"}])
        status, _ = self.request("/api/events", {"events": [{"type": "move", "x": 4, "y": 2}]}, second)
        self.assertEqual(status, 200)

    def test_disconnected_drag_is_released_automatically(self):
        token = self.pair()
        previous_timeout = server.DRAG_TIMEOUT
        server.DRAG_TIMEOUT = 0.1
        try:
            status, _ = self.request("/api/events", {"events": [{"type": "drag_start"}]}, token)
            self.assertEqual(status, 200)
            time.sleep(0.25)
            self.assertEqual(self.controller.events, [{"type": "drag_start"}, {"type": "drag_end"}])
        finally:
            server.DRAG_TIMEOUT = previous_timeout

    def test_status_reports_accessibility_to_paired_devices(self):
        token = self.pair()
        status, result = self.request("/api/status", token=token)
        self.assertEqual(status, 200)
        self.assertTrue(result["accessibility"])


if __name__ == "__main__":
    unittest.main()
