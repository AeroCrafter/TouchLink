import hashlib
import hmac
import importlib.util
import json
from pathlib import Path
import socket
import ssl
import plistlib
import struct
import tempfile
import threading
import unittest

import server

ROOT = Path(__file__).resolve().parents[1]
BRIDGE_PATH = ROOT / 'native_bridge.py'
if BRIDGE_PATH.exists():
    spec = importlib.util.spec_from_file_location('native_bridge', BRIDGE_PATH)
    bridge = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(bridge)
else:
    bridge = None


class RecordingController:
    def __init__(self):
        self.events = []
    def status(self):
        return {'accessibility': True}
    def dispatch(self, event):
        self.events.append(event)
        return {'ok': True}


class BridgeExistsTest(unittest.TestCase):
    def test_native_bridge_exists(self):
        self.assertIsNotNone(bridge, 'Implement the persistent native connection')


@unittest.skipUnless(bridge, 'Native bridge has not been implemented yet')
class BridgeProtocolTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.store_path = Path(self.temp.name) / 'pairings.json'
        self.store = bridge.PairingStore(self.store_path)
        self.controller = RecordingController()
        self.state = server.RemoteState('12345678', self.controller)
        self.sockets = []

    def tearDown(self):
        for sock in self.sockets:
            try:
                sock.close()
            except OSError:
                pass
        self.state.close()
        self.temp.cleanup()

    def connect(self):
        client, host = socket.socketpair()
        client.settimeout(2)
        self.sockets.extend([client, host])
        threading.Thread(target=bridge.serve_peer, args=(host, self.state, self.store, 'test-certificate', 'test-device'), daemon=True).start()
        reader = client.makefile('rb')
        hello = json.loads(reader.readline())
        return client, reader, hello

    def send(self, client, item):
        client.sendall(json.dumps(item).encode() + b'\n')

    def pair(self, client, reader):
        self.send(client, {'type': 'pair', 'deviceID': 'test-phone', 'code': '12345678'})
        response = json.loads(reader.readline())
        self.assertEqual(response['type'], 'paired')
        return response['token']

    def test_pairing_delivers_events_over_one_persistent_connection(self):
        client, reader, hello = self.connect()
        self.assertEqual(hello['type'], 'hello')
        self.pair(client, reader)
        event = {'type': 'move', 'x': 10, 'y': -3}
        self.send(client, {'type': 'event', 'event': event})
        self.send(client, {'type': 'ping', 'id': 17})
        self.assertEqual(json.loads(reader.readline()), {'type': 'pong', 'id': 17})
        self.assertEqual(self.controller.events, [event])

    def test_reconnect_authenticates_against_persisted_pairing(self):
        client, reader, _ = self.connect()
        token = self.pair(client, reader)
        client.shutdown(socket.SHUT_RDWR)
        reader.close()
        client.close()
        store = bridge.PairingStore(self.store_path)
        self.assertEqual(store.server_id, self.store.server_id)
        self.assertEqual(store.token_for('test-phone'), token)
        client2, reader2, hello = self.connect()
        proof = hmac.new(token.encode(), bytes.fromhex(hello['nonce']), hashlib.sha256).hexdigest()
        self.send(client2, {'type': 'auth', 'deviceID': 'test-phone', 'proof': proof})
        self.assertEqual(json.loads(reader2.readline())['type'], 'authenticated')
        self.send(client2, {'type': 'event', 'event': {'type': 'click', 'button': 'right'}})
        self.send(client2, {'type': 'ping', 'id': 1})
        self.assertEqual(json.loads(reader2.readline())['type'], 'pong')
        self.assertEqual(self.controller.events[-1], {'type': 'click', 'button': 'right'})

    def test_unauthenticated_devices_cannot_control_the_computer(self):
        client, reader, _ = self.connect()
        self.send(client, {'type': 'event', 'event': {'type': 'click', 'button': 'left'}})
        response = json.loads(reader.readline())
        self.assertEqual(response['type'], 'error')
        self.assertEqual(self.controller.events, [])

    def test_unpair_removes_the_persisted_device_secret(self):
        client, reader, _ = self.connect()
        token = self.pair(client, reader)
        self.send(client, {'type': 'unpair'})
        self.assertEqual(json.loads(reader.readline())['type'], 'unpaired')
        self.assertIsNone(self.store.token_for('test-phone'))
        client2, reader2, hello = self.connect()
        proof = hmac.new(token.encode(), bytes.fromhex(hello['nonce']), hashlib.sha256).hexdigest()
        self.send(client2, {'type': 'auth', 'deviceID': 'test-phone', 'proof': proof})
        self.assertEqual(json.loads(reader2.readline())['type'], 'error')

    def test_invalid_reconnect_proof_is_rejected(self):
        client, reader, _ = self.connect()
        self.pair(client, reader)
        client2, reader2, _ = self.connect()
        self.send(client2, {'type': 'auth', 'deviceID': 'test-phone', 'proof': '0' * 64})
        self.assertEqual(json.loads(reader2.readline())['type'], 'error')
        self.assertEqual(self.controller.events, [])


@unittest.skipUnless(bridge, 'Native bridge has not been implemented yet')
class TransportTest(unittest.TestCase):
    def test_tls_identity_is_persistent_and_encrypts_connections(self):
        self.assertTrue(hasattr(bridge, 'tls_identity'), 'Implement encrypted Wi-Fi connections')
        with tempfile.TemporaryDirectory() as directory:
            context, fingerprint = bridge.tls_identity(Path(directory))
            _, second = bridge.tls_identity(Path(directory))
            self.assertEqual(fingerprint, second)
            listener = socket.socket()
            listener.bind(('127.0.0.1', 0))
            listener.listen()
            def accept():
                connection, _ = listener.accept()
                with context.wrap_socket(connection, server_side=True) as secure:
                    secure.sendall(b'hello')
                listener.close()
            thread = threading.Thread(target=accept)
            thread.start()
            client_context = ssl.create_default_context()
            client_context.check_hostname = False
            client_context.verify_mode = ssl.CERT_NONE
            with socket.create_connection(listener.getsockname()) as connection:
                with client_context.wrap_socket(connection, server_hostname='TouchLink') as secure:
                    self.assertEqual(hashlib.sha256(secure.getpeercert(binary_form=True)).hexdigest(), fingerprint)
                    self.assertEqual(secure.recv(5), b'hello')
            thread.join(timeout=2)
            self.assertFalse(thread.is_alive())

    def test_usbmuxd_enumeration_and_port_connection(self):
        self.assertTrue(hasattr(bridge, 'list_usb_devices'), 'Implement automatic USB discovery')
        self.assertTrue(hasattr(bridge, 'connect_usb_device'), 'Implement USB port forwarding')
        with tempfile.TemporaryDirectory() as directory:
            path = str(Path(directory) / 'mux.sock')
            listener = socket.socket(socket.AF_UNIX)
            listener.bind(path)
            listener.listen()
            requests = []
            def read_exact(sock, size):
                data = b''
                while len(data) < size:
                    data += sock.recv(size - len(data))
                return data
            def send(sock, value):
                data = plistlib.dumps(value)
                sock.sendall(struct.pack('<IIII', 16 + len(data), 1, 8, 1) + data)
            def fake_mux():
                for index in range(2):
                    connection, _ = listener.accept()
                    with connection:
                        size, _, _, _ = struct.unpack('<IIII', read_exact(connection, 16))
                        requests.append(plistlib.loads(read_exact(connection, size - 16)))
                        if index == 0:
                            send(connection, {'DeviceList': [
                                {'DeviceID': 42, 'Properties': {'ConnectionType': 'USB'}},
                                {'DeviceID': 43, 'Properties': {'ConnectionType': 'Network'}},
                            ]})
                        else:
                            send(connection, {'MessageType': 'Result', 'Number': 0})
                            connection.sendall(b'hello')
                listener.close()
            thread = threading.Thread(target=fake_mux)
            thread.start()
            self.assertEqual(bridge.list_usb_devices(path), [42])
            with bridge.connect_usb_device(path, 42, 28766) as tunnel:
                self.assertEqual(tunnel.recv(5), b'hello')
            thread.join(timeout=2)
            self.assertEqual(requests[0]['MessageType'], 'ListDevices')
            self.assertEqual(requests[1]['MessageType'], 'Connect')
            self.assertEqual(requests[1]['DeviceID'], 42)
            self.assertEqual(requests[1]['PortNumber'], socket.htons(28766))


if __name__ == '__main__':
    unittest.main()
