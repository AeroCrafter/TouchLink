# TouchLink

Use your **iPhone as a Mac trackpad** and type from your iPad. Connect over USB at your desk, then unplug and keep going on Wi-Fi.

[Try the gestures in your browser](https://aerocrafter.github.io/TouchLink/) · [中文安装指南](README.zh-CN.md) · [Report a problem](https://github.com/AeroCrafter/TouchLink/issues)

## Start here

- **Try it now.** Swipe on the black pad in the [live demo](https://aerocrafter.github.io/TouchLink/). The cursor moves inside the page. Tap to change the background. No pairing required.
- **Control your own Mac.** The release contains source code. Open `mobile/TouchLink.xcodeproj` in Xcode, select your signing team for both app targets, run TouchLinkMac on My Mac and TouchLink on your connected iPhone or iPad. See [first pairing](#using-it).
- **Build from the terminal.** Follow the [build steps](#build) from the repository root.

<details>
<summary>See the iPhone trackpad and iPad keyboard</summary>

| iPhone | iPad |
| --- | --- |
| ![iPhone trackpad](docs/iphone-trackpad.png) | ![iPad keyboard](docs/ipad-keyboard.png) |

</details>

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
# From the repository root. The Makefile runs XcodeGen.
# Set TEAM and DEVICE to your own signing team and connected device IDs.

make mac TEAM="$TEAM"      # → build/Build/Products/Release/TouchLink.app
make ios DEVICE="$DEVICE" TEAM="$TEAM"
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
- The iOS client requires a local build. TouchLink is not listed in the App Store.

## Tests

```sh
python3 -m unittest discover -s tests -v
node --test tests/*.test.js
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

## Setup skill

The optional [TouchLink setup skill](skills/touchlink-setup/SKILL.md) helps coding agents diagnose build and pairing issues. You can also run its read-only Mac check directly from the checkout, without an agent or an API key.

```sh
python3 skills/touchlink-setup/scripts/check.py
```

## Contributing

Device reports are especially useful. Include your OS versions, USB or Wi-Fi, the exact gesture and what happened. Remove codes, tokens and device identifiers. For browser gesture changes, run `cp web/gesture.js docs/gesture.js` and `node --test tests/*.test.js`. A test keeps the website and browser client in sync.

## License

[MIT](LICENSE)
