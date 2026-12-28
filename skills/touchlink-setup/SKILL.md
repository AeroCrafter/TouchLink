---
name: touchlink-setup
description: Check Mac prerequisites and diagnose first pairing for AeroCrafter/TouchLink, the iPhone trackpad and iPad keyboard project. Use for building TouchLink, USB or Wi-Fi pairing, and connected-without-input reports.
---

Locate the checkout by its mobile/TouchLink.xcodeproj and native_bridge.py. Run the bundled scripts/check.py with Python 3 and the checkout path. Run without an argument to inspect the current directory. This read-only probe reports missing build requirements and does not enumerate devices, query pairing codes, ask for signing credentials or start a service.

Match the next step to the observed problem.

- No checkout or just evaluating gestures? Offer the [in-page demo](https://aerocrafter.github.io/TouchLink/). The round cursor is confined to that page.
- Xcode installed and the project present? The checked-in project can open directly. Select a signing team in Xcode and run TouchLinkMac on My Mac, then TouchLink on the connected device. The command-line build invokes XcodeGen from the checkout root. Keep existing signing and project settings.
- Mac missing from discovery? Check that the Mac service runs, the app has local network access on the handheld device, and the devices share a network. For USB, check the data cable and device trust. Ask which transport failed. Never request a pairing code in chat.
- Paired but no response? Check the Mac app under System Settings → Privacy & Security → Accessibility. Keep permission changes in the user's hands. Distinguish the browser fallback and its separate helper from the native application.
- Reproduce a gesture issue with the fewest touches possible. Record platform versions, input method, expected action and actual result. Exclude identifiers. Do not post a report without authorization.

End with what was actually verified and one next step. A successful prerequisite check does not establish a working device connection.
