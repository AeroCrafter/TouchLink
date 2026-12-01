#!/usr/bin/env python3
"""A small LAN-only bridge between a browser and the macOS input helper."""

import argparse
from collections import defaultdict, deque
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import math
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent
WEB = ROOT / "web"
MAX_BODY = 65536
MAX_EVENTS = 128
ATTEMPT_WINDOW = 300
MAX_ATTEMPTS = 5
DRAG_TIMEOUT = 4
LOCAL_NETWORKS = tuple(map(ipaddress.ip_network, ("127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16")))
MODIFIERS = {"shift", "control", "alt", "meta"}
SPECIAL_CODES = {
    "Backspace", "Delete", "Enter", "NumpadEnter", "Tab", "Escape", "Space",
    "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "Home", "End",
    "PageUp", "PageDown", "Minus", "Equal", "BracketLeft", "BracketRight",
    "Backslash", "Semicolon", "Quote", "Backquote", "Comma", "Period", "Slash",
}


def valid_key_code(code):
    return isinstance(code, str) and (code in SPECIAL_CODES or re.fullmatch(r"Key[A-Z]|Digit[0-9]|F(?:[1-9]|1[0-2])", code) is not None)


def valid_event(event):
    if not isinstance(event, dict) or not isinstance(event.get("type"), str):
        return False
    kind = event["type"]
    if kind in ("move", "scroll"):
        return set(event) == {"type", "x", "y"} and all(
            type(event[axis]) in (int, float) and abs(event[axis]) <= 200 and math.isfinite(event[axis])
            for axis in ("x", "y")
        )
    if kind == "click":
        return set(event) == {"type", "button"} and event["button"] in ("left", "right")
    if kind == "text":
        return (set(event) == {"type", "text"} and isinstance(event["text"], str)
                and 0 < len(event["text"]) <= 1000 and "\x00" not in event["text"]
                and not any(0xD800 <= ord(character) <= 0xDFFF for character in event["text"]))
    if kind == "key":
        modifiers = event.get("modifiers")
        return (set(event) == {"type", "code", "modifiers"} and valid_key_code(event.get("code"))
                and isinstance(modifiers, list) and len(modifiers) <= 4
                and all(isinstance(item, str) and item in MODIFIERS for item in modifiers)
                and len(set(modifiers)) == len(modifiers))
    return kind in ("drag_start", "drag_end", "drag_keepalive") and set(event) == {"type"}


def local_ipv4_addresses():
    addresses = set()
    try:
        result = subprocess.run(["/sbin/ifconfig"], capture_output=True, text=True, check=True)
        for candidate in re.findall(r"\binet\s+(\d+\.\d+\.\d+\.\d+)", result.stdout):
            address = ipaddress.ip_address(candidate)
            if not address.is_loopback and any(address in network for network in LOCAL_NETWORKS):
                addresses.add(candidate)
    except (OSError, subprocess.CalledProcessError):
        pass
    return sorted(addresses, key=lambda address: (address.startswith("169.254."), address))


class RemoteState:
    def __init__(self, code, controller):
        self.code = code
        self.controller = controller
        self.tokens = set()
        self.attempts = defaultdict(deque)
        self.lock = threading.RLock()
        self.drag_owner = None
        self.drag_timer = None
        self.drag_generation = 0

    def pair(self, ip, code):
        with self.lock:
            now = time.monotonic()
            attempts = self.attempts[ip]
            while attempts and attempts[0] <= now - ATTEMPT_WINDOW:
                attempts.popleft()
            if len(attempts) >= MAX_ATTEMPTS:
                return 429, {"error": "尝试次数过多，请 5 分钟后再试。"}
            if not isinstance(code, str) or not re.fullmatch(r"[0-9]{8}", code) or not hmac.compare_digest(code, self.code):
                attempts.append(now)
                return 401, {"error": "配对码不正确。"}
            attempts.clear()
            token = secrets.token_urlsafe(32)
            self.tokens.add(token)
            return 200, {"token": token}

    def authorized(self, token):
        with self.lock:
            return token in self.tokens

    def revoke(self, token):
        with self.lock:
            self.tokens.discard(token)
            if self.drag_owner == token:
                if self.drag_timer:
                    self.drag_timer.cancel()
                self._release_drag()

    def _arm_drag_timeout(self):
        if self.drag_timer:
            self.drag_timer.cancel()
        self.drag_generation += 1
        generation = self.drag_generation
        self.drag_timer = threading.Timer(DRAG_TIMEOUT, self._release_drag, args=(generation,))
        self.drag_timer.daemon = True
        self.drag_timer.start()

    def _release_drag(self, generation=None):
        with self.lock:
            if generation is not None and generation != self.drag_generation:
                return
            if self.drag_owner is not None:
                try:
                    self.controller.dispatch({"type": "drag_end"})
                finally:
                    self.drag_owner = None
                    self.drag_timer = None
                    self.drag_generation += 1

    def close(self):
        with self.lock:
            if self.drag_timer:
                self.drag_timer.cancel()
            self._release_drag()

    def process(self, token, events):
        with self.lock:
            if token not in self.tokens:
                return 401, {"error": "请先配对。"}
            for event in events:
                kind = event["type"]
                if kind == "drag_start":
                    if self.drag_owner is not None:
                        return 409, {"error": "另一台设备正在拖动。"}
                elif kind in ("move", "click", "drag_end", "drag_keepalive"):
                    if self.drag_owner is not None and self.drag_owner != token:
                        return 409, {"error": "另一台设备正在拖动。"}
                    if kind in ("drag_end", "drag_keepalive") and self.drag_owner is None:
                        continue
                if kind == "drag_keepalive":
                    self._arm_drag_timeout()
                    continue
                result = self.controller.dispatch(event)
                if not result.get("ok"):
                    return 503, {"error": result.get("error", "电脑端暂时无法接收输入。")}
                if kind == "drag_start":
                    self.drag_owner = token
                    self._arm_drag_timeout()
                elif kind == "drag_end":
                    self.drag_owner = None
                    self.drag_generation += 1
                    if self.drag_timer:
                        self.drag_timer.cancel()
                        self.drag_timer = None
                elif kind == "move" and self.drag_owner == token:
                    self._arm_drag_timeout()
            return 200, {"ok": True}


class RemoteHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    state = None

    def __init__(self, address, state):
        super().__init__(address, RemoteHandler)
        self.state = state
        self.allowed_hosts = set(local_ipv4_addresses()) | {"127.0.0.1", "localhost"}
        self.allowed_hosts.add(address[0])

    def server_close(self):
        if self.state is not None:
            self.state.close()
        super().server_close()


class RemoteHandler(BaseHTTPRequestHandler):
    server_version = "TouchLink"
    sys_version = ""

    def log_message(self, format, *args):
        pass

    def _safe_request(self):
        try:
            remote = ipaddress.ip_address(self.client_address[0])
            host = urlsplit("//" + self.headers.get("Host", "")).hostname
        except ValueError:
            return False
        return (any(remote in network for network in LOCAL_NETWORKS) and host in self.server.allowed_hosts
                and self.headers.get("Sec-Fetch-Site", "") != "cross-site")

    def _json(self, status, payload):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(body)

    def _token(self):
        authorization = self.headers.get("Authorization", "")
        return authorization[7:] if authorization.startswith("Bearer ") else ""

    def _read_json(self):
        if self.headers.get_content_type() != "application/json":
            self._json(415, {"error": "需要 JSON 请求。"})
            return None
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= MAX_BODY:
                raise ValueError("invalid length")
            payload = json.loads(self.rfile.read(length))
            if not isinstance(payload, dict):
                raise ValueError("not an object")
            return payload
        except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
            self._json(400, {"error": "请求格式不正确。"})
            return None

    def do_GET(self):
        if not self._safe_request():
            self._json(403, {"error": "只允许本地网络连接。"})
            return
        path = urlsplit(self.path).path
        if path == "/api/status":
            if not self.server.state.authorized(self._token()):
                self._json(401, {"error": "请先配对。"})
                return
            try:
                self._json(200, self.server.state.controller.status())
            except (OSError, RuntimeError):
                self._json(503, {"error": "电脑端输入服务未运行。"})
            return
        files = {"/": ("index.html", "text/html"), "/app.css": ("app.css", "text/css"), "/app.js": ("app.js", "text/javascript"), "/gesture.js": ("gesture.js", "text/javascript"), "/keyboard.js": ("keyboard.js", "text/javascript")}
        if path not in files:
            self._json(404, {"error": "页面不存在。"})
            return
        filename, content_type = files[path]
        try:
            content = (WEB / filename).read_bytes()
        except OSError:
            self._json(404, {"error": "页面不存在。"})
            return
        self.send_response(200)
        self.send_header("Content-Type", content_type + "; charset=utf-8")
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'self'; style-src 'self'; script-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(content)

    def do_POST(self):
        if not self._safe_request():
            self._json(403, {"error": "只允许本地网络连接。"})
            return
        path = urlsplit(self.path).path
        if path not in ("/api/pair", "/api/events", "/api/disconnect"):
            self._json(404, {"error": "页面不存在。"})
            return
        if path in ("/api/events", "/api/disconnect") and not self.server.state.authorized(self._token()):
            self._json(401, {"error": "请先配对。"})
            return
        payload = self._read_json()
        if payload is None:
            return
        if path == "/api/pair":
            status, result = self.server.state.pair(self.client_address[0], payload.get("code"))
        elif path == "/api/disconnect":
            try:
                self.server.state.revoke(self._token())
                status, result = 200, {"ok": True}
            except (OSError, RuntimeError):
                status, result = 503, {"error": "电脑端输入服务未运行。"}
        else:
            events = payload.get("events")
            if not isinstance(events, list) or not 0 < len(events) <= MAX_EVENTS or not all(valid_event(event) for event in events):
                self._json(400, {"error": "输入数据不正确。"})
                return
            try:
                status, result = self.server.state.process(self._token(), events)
            except (OSError, RuntimeError):
                status, result = 503, {"error": "电脑端输入服务未运行。"}
        self._json(status, result)


def create_server(host, port, code, controller):
    return RemoteHTTPServer((host, port), RemoteState(code, controller))


class SocketController:
    """Input relay running inside the signed Mac app (so Accessibility is
    granted once for TouchLink itself)."""

    def __init__(self, port, timeout=30):
        self.port = int(port)
        self.socket = None
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                self.socket = socket.create_connection(("127.0.0.1", self.port), timeout=1)
                break
            except OSError:
                time.sleep(0.2)
        if self.socket is None:
            raise RuntimeError("无法连接 Mac App 的输入服务。")
        self.socket.settimeout(30)
        self.reader = self.socket.makefile("rb")
        self.lock = threading.Lock()

    def _request(self, data):
        with self.lock:
            if self.socket is None:
                raise RuntimeError("input relay stopped")
            self.socket.sendall(json.dumps(data, ensure_ascii=False).encode("utf-8") + b"\n")
            response = self.reader.readline()
            if not response:
                raise RuntimeError("input relay stopped")
            return json.loads(response)

    def status(self):
        return self._request({"type": "status"})

    def dispatch(self, event):
        return self._request(event)

    def close(self):
        if self.socket:
            try:
                self.socket.close()
            finally:
                self.socket = None


class NativeController:
    def __init__(self, executable):
        self.process = subprocess.Popen([str(executable), "--prompt-accessibility"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
        self.lock = threading.Lock()

    def _request(self, data):
        with self.lock:
            if self.process.poll() is not None:
                raise RuntimeError("input helper stopped")
            self.process.stdin.write(json.dumps(data, ensure_ascii=False) + "\n")
            self.process.stdin.flush()
            response = self.process.stdout.readline()
            if not response:
                raise RuntimeError("input helper stopped")
            return json.loads(response)

    def status(self):
        return self._request({"type": "status"})

    def dispatch(self, event):
        return self._request(event)

    def close(self):
        self.process.terminate()
        try:
            self.process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            self.process.kill()


def support_directory():
    return Path.home() / "Library" / "Application Support" / "TouchLink"


def helper_build_root():
    return Path(os.environ.get("TOUCHLINK_BUILD_DIR", str(support_directory() / "HelperBuild")))


def signing_identity():
    """Prefer a stable Apple Development identity so macOS remembers the
    Accessibility grant across rebuilds; fall back to ad-hoc signing."""
    try:
        result = subprocess.run(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"],
                                capture_output=True, text=True, check=True)
    except (OSError, subprocess.CalledProcessError):
        return "-"
    identities = re.findall(r'"(Apple Development: [^"]+)"', result.stdout)
    preferred = [item for item in identities if os.environ.get("TOUCHLINK_SIGN_IDENTITY", "") in item] or identities
    return preferred[0] if preferred else "-"


def build_helper():
    source = ROOT / "native" / "Controller.swift"
    info = ROOT / "native" / "Info.plist"
    bundled = ROOT / "TouchLink Helper.app" / "Contents"
    bundled_executable = bundled / "MacOS" / "TouchLinkHelper"
    if bundled_executable.exists():
        return bundled_executable
    build_root = helper_build_root()
    bundle = build_root / "TouchLink Helper.app" / "Contents"
    executable = bundle / "MacOS" / "TouchLinkHelper"
    if executable.exists() and executable.stat().st_mtime >= max(source.stat().st_mtime, info.stat().st_mtime):
        return executable
    compiler = shutil.which("swiftc")
    if not compiler:
        raise RuntimeError("找不到 Swift 编译器，请先安装 Xcode 或 Xcode 命令行工具。")
    executable.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(info, bundle / "Info.plist")
    print("正在准备 Mac 输入服务，首次启动可能需要一点时间…", flush=True)
    subprocess.run([compiler, "-O", str(source), "-o", str(executable)], check=True)
    codesign = shutil.which("codesign")
    if codesign:
        subprocess.run([codesign, "--force", "--sign", signing_identity(), str(bundle.parent)],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return executable


def _graceful_terminate(signum, frame):
    raise KeyboardInterrupt


def watch_parent_process():
    """Exit when the launching Mac app dies, so no orphaned bridge survives."""
    parent = os.getppid()
    def watch():
        while True:
            time.sleep(2)
            if os.getppid() != parent:
                try:
                    os.kill(os.getpid(), signal.SIGINT)
                except OSError:
                    pass
                return
    threading.Thread(target=watch, daemon=True).start()


def main():
    signal.signal(signal.SIGTERM, _graceful_terminate)
    parser = argparse.ArgumentParser(description="用手机触控板和 iPad 键盘控制 Mac")
    parser.add_argument("--port", type=int, default=8765, help="监听端口（默认 8765）")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.exit(1, "电脑端目前需要 macOS。\n")
    watch_parent_process()
    helper = None
    try:
        relay_port = os.environ.get("TOUCHLINK_INPUT_PORT")
        helper = SocketController(relay_port) if relay_port else NativeController(build_helper())
        code = os.environ.get("TOUCHLINK_PAIR_CODE") or f"{secrets.randbelow(100000000):08d}"
        try:
            httpd = create_server("0.0.0.0", args.port, code, helper)
        except OSError:
            httpd = create_server("0.0.0.0", 0, code, helper)
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        if helper:
            helper.close()
        parser.exit(1, f"启动失败：{error}\n")
    bridge = None
    try:
        from native_bridge import NativeBridge
        data_dir = Path(os.environ.get("TOUCHLINK_DATA_DIR", str(Path.home() / "Library" / "Application Support" / "TouchLink")))
        bridge = NativeBridge(httpd.state, data_dir)
        bridge_port = bridge.start()
        status = helper.status()

        status_file = support_directory() / "status.json"

        def python_accessibility():
            try:
                import ctypes
                lib = ctypes.CDLL('/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices')
                lib.AXIsProcessTrusted.restype = ctypes.c_bool
                return bool(lib.AXIsProcessTrusted())
            except (OSError, AttributeError):
                return None

        def write_status(accessibility):
            try:
                status_file.write_text(json.dumps({
                    "code": code,
                    "accessibility": bool(accessibility),
                    "pythonAccessibility": python_accessibility(),
                    "nativePort": bridge_port,
                    "httpPort": httpd.server_port,
                    "pid": os.getpid(),
                    "updated": time.time(),
                }), encoding="utf-8")
            except OSError:
                pass
        write_status(status.get("accessibility"))
        print("\nTouchLink 已启动。iPhone / iPad App 可自动连接 Wi-Fi 或 USB。")
        addresses = local_ipv4_addresses()
        if not addresses:
            print("未发现局域网地址，请检查 Mac 是否已连接 Wi-Fi。")
        for address in addresses:
            print(f"  打开地址：http://{address}:{httpd.server_port}")
        print(f"  配对码：{code}")
        if not status.get("accessibility"):
            print("\n请在系统设置 → 隐私与安全性 → 辅助功能中允许 TouchLink Helper。")
        else:
            print("辅助功能已就绪。")

        def watch_accessibility():
            granted = None
            while True:
                try:
                    current = bool(helper.status().get("accessibility"))
                except (OSError, RuntimeError, ValueError):
                    return
                if current != granted:
                    granted = current
                    write_status(current)
                    print("辅助功能已就绪。" if current else
                          "需要辅助功能权限：请在系统设置 → 隐私与安全性 → 辅助功能中允许 TouchLink Helper。", flush=True)
                time.sleep(2)

        threading.Thread(target=watch_accessibility, daemon=True).start()
        print("\n保持此窗口打开；按 Control+C 结束。仅在可信任的网络中使用。\n", flush=True)
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\n正在退出…")
    finally:
        if bridge:
            bridge.close()
        httpd.server_close()
        helper.close()


if __name__ == "__main__":
    main()
