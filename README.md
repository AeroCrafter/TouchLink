# TouchLink

Your iPhone as a Mac trackpad, your iPad as a Mac keyboard.

Open the app and it connects: USB while the cable is in, Wi-Fi when it's pulled. The Mac side is a small background app — install once, start at login, no window and no Dock icon.

| iPhone | iPad |
| --- | --- |
| ![iPhone trackpad](docs/iphone-trackpad.png) | ![iPad keyboard](docs/ipad-keyboard.png) |

Devices connect straight to the background service, no window to open first:

![Automatic connection](docs/auto-connect.png)

## What it does

- The whole screen is the trackpad: pure black, no chrome.
- One finger to move, tap, double-tap, press and drag. Two fingers to right-click, scroll with inertia, or pinch to zoom.
- Three fingers to drag, four fingers up or down for Mission Control, four left or right to switch desktops.
- Pointer acceleration tuned so slow moves are precise and fast flicks go further, close to a MacBook trackpad.
- A keyboard button slides the keyboard in and out; the black strip above it still moves the pointer.
- With a Magic Keyboard, keys are forwarded as raw key codes and typed by the Mac's own input method, so Chinese candidates appear on the Mac screen.
- The top left shows the current link and live latency (USB is usually 1–2 ms, Wi-Fi a few milliseconds).
- Haptics on iPhone taps, plus a dot following your finger and a ripple on click on both devices.
- A lock button in the top right stops accidental taps from leaving the session.

## How it connects

```
iPhone / iPad                    Mac
┌──────────────────┐      ┌───────────────────────────┐
│ trackpad, keys   │ USB  │ background app            │
│ pairing, TLS     │◄────►│ Python bridge, Bonjour    │
└──────────────────┘Wi-Fi └───────────────────────────┘
```

- **USB**: the iOS side listens on `127.0.0.1:28766`; the Mac side maps the device port through usbmuxd and connects over TLS. The cable is the trust, so pairing is automatic.
- **Wi-Fi**: the Mac advertises `_touchlink._tcp` over Bonjour; the device connects over TLS with certificate pinning. The pairing code is asked for once, on the first connection.
- Both links disable Nagle (`TCP_NODELAY`), so events go out one at a time.
- Input is injected inside the Mac app's own process, so Accessibility permission goes to TouchLink and nothing else.

A browser version is still in the repo (`http://<mac-ip>:8765`, enter the pairing code). It needs the external helper in `native/` and is only a fallback.

## Layout

```
mobile/
  App/            iOS UI, connection handling, trackpad and keyboard
  Shared/         gestures and input encoding, compiled by the tests too
  Mac/            macOS menu bar app, input injection, LaunchAgent
  UITests/        on-device UI tests
  project.yml     XcodeGen project description
server.py         HTTP and browser bridge
native_bridge.py  USB (usbmuxd) and Bonjour service
native/           external input helper, browser version only
web/              browser trackpad
tests/            Python and JavaScript tests
```

## Requirements

- macOS 13 or newer, Xcode 15+
- XcodeGen (`brew install xcodegen`); a generated `TouchLink.xcodeproj` is checked in, so you can also just open it
- Python 3.9+ — macOS's `/usr/bin/python3` works once Command Line Tools are installed, or use Homebrew's
- iPhone or iPad on iOS 16+

## Build

```sh
cd mobile && xcodegen generate

make mac TEAM=<your team id>      # → build/Build/Products/Release/TouchLink.app
make ios DEVICE=<device udid> TEAM=<your team id>
make test
```

`TEAM` is the Team ID from your Xcode account (Signing & Capabilities). A free Apple ID works; builds expire after 7 days, then run `make ios` again.

On first launch macOS asks for Accessibility: **System Settings → Privacy & Security → Accessibility → TouchLink**. Without it the app connects but can't inject input.

## Using it

1. Open `TouchLink.app` on the Mac. The window shows an 8-digit pairing code; after that the app lives in the menu bar.
2. Open TouchLink on the iPhone or iPad. On the same Wi-Fi the Mac appears in the list; with a cable it pairs by itself.
3. Enter the code once for a pure Wi-Fi connection. The device remembers the Mac.
4. Swipe to move the pointer, tap for left click. On iPad, tap the keyboard icon in the top right to type.

To stop the background service completely: menu bar icon → "Quit and stop the background service". Open the app again to bring the window back.

## Known limits

- **The Mac app has to run.** macOS has no way to inject input events from the network, so any phone-controls-Mac setup needs a local process with Accessibility permission. TouchLink just tries to stay out of the way.
- The Mac side runs its bridge with the system Python 3, so a Mac without Python needs one installed (`brew install python@3.13` or Command Line Tools). Bundling the runtime into the app is the plan.
- Free Apple ID builds last 7 days; a paid account lasts a year.
- System shortcuts (switching apps, force quit) are swallowed by iOS and macOS and can't be forwarded.
- Personal use only, not on the App Store.

## Tests

```sh
python3 -m unittest discover -s tests -v   # 27 cases
node --test tests/*.test.js                # 9 cases
```

- Python tests cover the HTTP bridge, pairing auth, TLS, event validation and the helper protocol.
- `test_mobile_core.py` and `test_mobile_network.py` compile the Swift input core and a real network client to check gesture encoding, USB priority and automatic pairing.
- CI runs the Swift gesture tracker, native helper, bridge, server and browser tests. To include Bonjour discovery and the switch from Wi-Fi to simulated USB, run `make test` on a Mac. The fixture records input events in a temporary directory.
- For a physical device, set `TOUCHLINK_TEST_USB=real` or `TOUCHLINK_TEST_USB=late` when running `tests/mobile_fixture.py`. The latter waits for pairing before starting USB discovery.
- The UI tests need an unlocked device connected to a Mac and walk the path from automatic connection to trackpad, keyboard and typed text.

## Security and privacy

- First pairing needs the code shown on the Mac; afterwards the device proves itself with HMAC, and Wi-Fi runs over TLS with a pinned certificate.
- The service only listens on loopback and the local network, and checks where requests come from.
- No accounts, no cloud, no analytics. Traffic stays on your network.
- The USB link only works for a physically connected Mac that has already been trusted.

## License

[MIT](LICENSE)
