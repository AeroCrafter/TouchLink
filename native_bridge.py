"""Persistent native-device transport for Wi-Fi and USB."""
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import socket
import subprocess
import tempfile
import threading
import uuid

from server import valid_event

MAX_FRAME = 65536


class PairingStore:
    def __init__(self, path):
        self.path = Path(path)
        self.lock = threading.RLock()
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        if self.path.exists():
            with self.path.open('r', encoding='utf-8') as file:
                self.data = json.load(file)
            if not isinstance(self.data.get('serverID'), str) or not isinstance(self.data.get('devices'), dict):
                raise ValueError('invalid pairing store')
        else:
            self.data = {'serverID': str(uuid.uuid4()), 'devices': {}}
            self._save()

    @property
    def server_id(self):
        return self.data['serverID']

    def token_for(self, device_id):
        with self.lock:
            return self.data['devices'].get(device_id)

    def pair(self, device_id, token):
        with self.lock:
            self.data['devices'][device_id] = token
            self._save()

    def remove(self, device_id):
        with self.lock:
            if device_id in self.data['devices']:
                del self.data['devices'][device_id]
                self._save()

    def _save(self):
        descriptor, name = tempfile.mkstemp(prefix='.pairings-', dir=self.path.parent)
        try:
            with os.fdopen(descriptor, 'w', encoding='utf-8') as file:
                json.dump(self.data, file, ensure_ascii=False)
                file.flush()
                os.fsync(file.fileno())
            os.chmod(name, 0o600)
            os.replace(name, self.path)
        finally:
            if os.path.exists(name):
                os.unlink(name)


def _send(stream, message):
    stream.sendall(json.dumps(message, ensure_ascii=False, separators=(',', ':')).encode('utf-8') + b'\n')


def serve_peer(stream, state, store, certificate_hash, peer_name):
    """Authenticate one device, then process its ordered events on the same stream."""
    session = None
    session_device_id = None
    nonce = secrets.token_bytes(32)
    try:
        stream.settimeout(120)
        _send(stream, {'type': 'hello', 'serverID': store.server_id, 'name': socket.gethostname(),
                       'certificate': certificate_hash, 'nonce': nonce.hex()})
        with stream.makefile('rb') as reader:
            while True:
                line = reader.readline(MAX_FRAME + 1)
                if not line or len(line) > MAX_FRAME or not line.endswith(b'\n'):
                    break
                try:
                    message = json.loads(line)
                except (ValueError, UnicodeDecodeError):
                    break
                if not isinstance(message, dict):
                    break
                kind = message.get('type')
                if session is None and kind in ('pair', 'auth'):
                    device_id = message.get('deviceID')
                    if not isinstance(device_id, str) or not re.fullmatch(r'[A-Za-z0-9._-]{1,100}', device_id):
                        _send(stream, {'type': 'error', 'message': '设备信息不正确。'})
                        continue
                    if kind == 'pair' and peer_name.startswith('usb-') and message.get('code') in (None, ''):
                        token = secrets.token_urlsafe(32)
                        with state.lock:
                            state.tokens.add(token)
                        store.pair(device_id, token)
                        response = {'type': 'paired', 'token': token}
                    elif kind == 'pair':
                        status, result = state.pair(peer_name, message.get('code'))
                        if status != 200:
                            _send(stream, {'type': 'error', 'message': result['error']})
                            continue
                        token = result['token']
                        state.revoke(token)
                        store.pair(device_id, token)
                        response = {'type': 'paired', 'token': token}
                    else:
                        token = store.token_for(device_id)
                        proof = message.get('proof')
                        expected = hmac.new(token.encode(), nonce, hashlib.sha256).hexdigest() if isinstance(token, str) else ''
                        if not isinstance(proof, str) or not re.fullmatch(r'[0-9a-f]{64}', proof) or not hmac.compare_digest(proof, expected):
                            _send(stream, {'type': 'error', 'message': '配对已失效，请重新配对。'})
                            continue
                        response = {'type': 'authenticated'}
                    session_device_id = device_id
                    session = secrets.token_urlsafe(32)
                    with state.lock:
                        state.tokens.add(session)
                    response['accessibility'] = bool(state.controller.status().get('accessibility'))
                    _send(stream, response)
                    stream.settimeout(30)
                elif session is None:
                    _send(stream, {'type': 'error', 'message': '请先配对。'})
                elif kind == 'event':
                    event = message.get('event')
                    if not valid_event(event):
                        _send(stream, {'type': 'error', 'message': '输入数据不正确。'})
                        continue
                    status, result = state.process(session, [event])
                    if status != 200:
                        _send(stream, {'type': 'error', 'message': result.get('error', '输入失败。')})
                elif kind == 'ping':
                    identifier = message.get('id')
                    if isinstance(identifier, int) and not isinstance(identifier, bool) and 0 <= identifier <= 2**53:
                        _send(stream, {'type': 'pong', 'id': identifier})
                elif kind == 'status':
                    _send(stream, {'type': 'status', **state.controller.status()})
                elif kind == 'unpair':
                    store.remove(session_device_id)
                    _send(stream, {'type': 'unpaired'})
                    break
                else:
                    _send(stream, {'type': 'error', 'message': '无法识别的操作。'})
    except (OSError, ValueError, RuntimeError):
        pass
    finally:
        if session:
            try:
                state.revoke(session)
            except (OSError, RuntimeError):
                pass
        try:
            stream.close()
        except OSError:
            pass


def tls_identity(directory):
    import ssl
    import subprocess

    directory = Path(directory)
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    certificate, key = directory / 'identity.pem', directory / 'identity-key.pem'
    if not certificate.exists() or not key.exists():
        with tempfile.TemporaryDirectory(dir=directory) as temporary:
            temporary = Path(temporary)
            new_certificate, new_key = temporary / 'cert.pem', temporary / 'key.pem'
            subprocess.run([
                '/usr/bin/openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
                '-keyout', str(new_key), '-out', str(new_certificate),
                '-days', '3650', '-subj', '/CN=TouchLink'
            ], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            os.chmod(new_key, 0o600)
            os.chmod(new_certificate, 0o600)
            os.replace(new_key, key)
            os.replace(new_certificate, certificate)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(str(certificate), str(key))
    der = ssl.PEM_cert_to_DER_cert(certificate.read_text(encoding='ascii'))
    return context, hashlib.sha256(der).hexdigest()


def _read_exact(stream, size):
    chunks = []
    while size:
        chunk = stream.recv(size)
        if not chunk:
            raise OSError('usbmuxd closed connection')
        chunks.append(chunk)
        size -= len(chunk)
    return b''.join(chunks)


def _mux_request(path, payload):
    import plistlib
    import struct

    stream = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    stream.settimeout(3)
    try:
        stream.connect(path)
        payload = {'ClientVersionString': 'TouchLink', 'ProgName': 'TouchLink', 'kLibUSBMuxVersion': 3, **payload}
        body = plistlib.dumps(payload)
        stream.sendall(struct.pack('<IIII', 16 + len(body), 1, 8, 1) + body)
        length, version, kind, tag = struct.unpack('<IIII', _read_exact(stream, 16))
        if length < 16 or length > 1024 * 1024 or version != 1 or kind != 8 or tag != 1:
            raise OSError('invalid usbmuxd response')
        response = plistlib.loads(_read_exact(stream, length - 16))
        if not isinstance(response, dict):
            raise OSError('invalid usbmuxd response')
        return stream, response
    except Exception:
        stream.close()
        raise


def list_usb_devices(path='/var/run/usbmuxd'):
    stream, result = _mux_request(path, {'MessageType': 'ListDevices'})
    with stream:
        return [device['DeviceID'] for device in result.get('DeviceList', [])
                if isinstance(device, dict) and type(device.get('DeviceID')) is int
                and isinstance(device.get('Properties'), dict)
                and device['Properties'].get('ConnectionType') == 'USB']


def connect_usb_device(path, device_id, port):
    stream, result = _mux_request(path, {'MessageType': 'Connect', 'DeviceID': device_id, 'PortNumber': socket.htons(port)})
    if result.get('Number') != 0:
        stream.close()
        raise OSError('device is not accepting USB connections')
    return stream


class NativeBridge:
    USB_PORT = 28766

    def __init__(self, state, directory):
        self.state = state
        self.directory = Path(directory)
        self.store = PairingStore(self.directory / 'pairings.json')
        self.context, self.certificate_hash = tls_identity(self.directory)
        self.stop_event = threading.Event()
        self.lock = threading.Lock()
        self.connections = set()
        self.usb_active = set()
        self.listener = None
        self.advertiser = None

    def start(self):
        import subprocess
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.listener.bind(('0.0.0.0', 0))
        self.listener.listen(16)
        self.listener.settimeout(1)
        port = self.listener.getsockname()[1]
        service_name = 'TouchLink-' + self.store.server_id[:8]
        # A previous crashed instance can leave an orphaned dns-sd advertiser
        # that points at a dead port and shadows the new one. Only reap
        # processes that were reparented to launchd (ppid 1), never anything
        # that merely mentions this string on a command line.
        try:
            listing = subprocess.run(['/bin/ps', '-axo', 'pid=,ppid=,command='],
                                     capture_output=True, text=True, check=True).stdout
            for line in listing.splitlines():
                fields = line.split(None, 2)
                if len(fields) != 3:
                    continue
                pid, ppid, command = fields
                if ppid == '1' and command.startswith(f'/usr/bin/dns-sd -R {service_name}'):
                    try:
                        os.kill(int(pid), 9)
                    except (OSError, ValueError):
                        pass
        except (OSError, subprocess.CalledProcessError):
            pass
        self.advertiser = subprocess.Popen([
            '/usr/bin/dns-sd', '-R', service_name,
            '_touchlink._tcp', 'local.', str(port)
        ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        threading.Thread(target=self._accept, daemon=True).start()
        threading.Thread(target=self._watch_usb, daemon=True).start()
        return port

    def _track(self, stream):
        with self.lock:
            if self.stop_event.is_set():
                stream.close()
                return False
            self.connections.add(stream)
            return True

    def _untrack(self, stream):
        with self.lock:
            self.connections.discard(stream)

    def _accept(self):
        import ipaddress
        from server import LOCAL_NETWORKS
        while not self.stop_event.is_set():
            try:
                stream, address = self.listener.accept()
                if not any(ipaddress.ip_address(address[0]) in network for network in LOCAL_NETWORKS):
                    stream.close()
                    continue
                stream.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                if self._track(stream):
                    threading.Thread(target=self._wifi_peer, args=(stream, address[0]), daemon=True).start()
            except socket.timeout:
                continue
            except OSError:
                break

    def _wifi_peer(self, stream, address):
        import ssl
        wrapped = None
        try:
            stream.settimeout(8)
            wrapped = self.context.wrap_socket(stream, server_side=True)
            self._untrack(stream)
            if not self._track(wrapped):
                return
            serve_peer(wrapped, self.state, self.store, self.certificate_hash, address)
        except (OSError, ssl.SSLError):
            pass
        finally:
            self._untrack(wrapped or stream)
            (wrapped or stream).close()

    def _watch_usb(self):
        while not self.stop_event.is_set():
            try:
                devices = list_usb_devices()
            except (OSError, ValueError):
                devices = []
            for device in devices:
                with self.lock:
                    if device in self.usb_active:
                        continue
                    self.usb_active.add(device)
                threading.Thread(target=self._usb_peer, args=(device,), daemon=True).start()
            self.stop_event.wait(2)

    def _usb_peer(self, device):
        stream = None
        try:
            stream = connect_usb_device('/var/run/usbmuxd', device, self.USB_PORT)
            if self._track(stream):
                serve_peer(stream, self.state, self.store, self.certificate_hash, 'usb-' + str(device))
        except (OSError, ValueError):
            pass
        finally:
            if stream:
                self._untrack(stream)
                stream.close()
            with self.lock:
                self.usb_active.discard(device)

    def close(self):
        self.stop_event.set()
        if self.listener:
            self.listener.close()
        if self.advertiser:
            self.advertiser.terminate()
            try:
                self.advertiser.wait(timeout=2)
            except subprocess.TimeoutExpired:
                self.advertiser.kill()
        with self.lock:
            connections = list(self.connections)
        for connection in connections:
            try:
                connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            connection.close()
