"""Run an isolated Mac receiver for native simulator and device UI tests."""
import json
import os
from pathlib import Path
import signal
import socket
import sys
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import server
from native_bridge import NativeBridge, serve_peer

output = Path(os.environ.get('TOUCHLINK_TEST_EVENTS', '/tmp/touchlink-ui-events.jsonl'))
directory = Path(os.environ.get('TOUCHLINK_TEST_DATA', '/tmp/touchlink-ui-fixture'))
output.unlink(missing_ok=True)

# simulated: the app runs in the Simulator and shares this Mac's loopback, so
#            the fake USB connection can dial 127.0.0.1 directly.
# real:      a physical device over USB; the bridge's own usbmuxd watcher dials
#            the app's listener on the device.
# late:      same as real, but the cable is only used after Wi-Fi pairing, which
#            exercises the wireless path first and the USB takeover afterwards.
USB_MODE = os.environ.get('TOUCHLINK_TEST_USB', 'simulated')


class Recorder:
    def status(self):
        return {'accessibility': True}
    def dispatch(self, event):
        with output.open('a', encoding='utf-8') as file:
            file.write(json.dumps(event, ensure_ascii=False) + '\n')
        return {'ok': True}


state = server.RemoteState('12345678', Recorder())
bridge = NativeBridge(state, directory)
bridge.store.data['serverID'] = '00000000-0000-4000-8000-000000000000'
bridge.store._save()
finished = threading.Event()


def usb_ready():
    with bridge.store.lock:
        return bool(bridge.store.data['devices'])


original_watch_usb = bridge._watch_usb
if USB_MODE == 'simulated':
    bridge._watch_usb = lambda: None
elif USB_MODE == 'late':
    def delayed_watch_usb():
        while not finished.is_set() and not usb_ready():
            finished.wait(0.2)
        if not finished.is_set():
            original_watch_usb()
    bridge._watch_usb = delayed_watch_usb
bridge.start()


def simulate_usb():
    while not finished.is_set() and not usb_ready():
        finished.wait(0.2)
    if finished.wait(5):
        return
    while not finished.is_set():
        try:
            stream = socket.create_connection(('127.0.0.1', bridge.USB_PORT), timeout=2)
            serve_peer(stream, state, bridge.store, bridge.certificate_hash, 'test-usb')
        except OSError:
            pass
        finished.wait(1)


if USB_MODE == 'simulated':
    threading.Thread(target=simulate_usb, daemon=True).start()

signal.signal(signal.SIGTERM, lambda *_: finished.set())
signal.signal(signal.SIGINT, lambda *_: finished.set())
print('READY', flush=True)
try:
    finished.wait()
finally:
    bridge.close()
    state.close()
