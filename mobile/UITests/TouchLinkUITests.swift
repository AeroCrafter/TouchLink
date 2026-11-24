import XCTest

final class TouchLinkUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    private func allowSystemAlerts(timeout: TimeInterval = 8) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for container in [springboard, XCUIApplication()] {
                let alert = container.alerts.firstMatch
                if alert.exists {
                    for label in ["Allow", "允许", "OK", "好"] where alert.buttons[label].exists {
                        alert.buttons[label].tap()
                        return
                    }
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
    }

    private func statusText(_ app: XCUIApplication) -> String {
        let element = app.descendants(matching: .any)["connection-status"]
        return element.exists ? (element.label.isEmpty ? element.value as? String ?? "" : element.label) : ""
    }

    private func waitForConnection(_ app: XCUIApplication, timeout: TimeInterval = 25) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let value = statusText(app)
            if value.contains("USB") || value.contains("Wi-Fi") { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return false
    }

    private func launch(_ app: XCUIApplication) {
        app.launchEnvironment["TOUCHLINK_PAIR_CODE"] = "12345678"
        app.launch()
    }

    private func waitForPairingScreenToGoAway(_ app: XCUIApplication) {
        let deadline = Date().addingTimeInterval(35)
        while Date() < deadline {
            if statusText(app).contains("USB") || statusText(app).contains("Wi-Fi") { return }
            if app.textFields["pairing-code"].exists {
                // The app was paired automatically; wait for the screen to go.
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        XCTFail("The app should pair automatically: \(statusText(app))")
    }

    func testAutomaticConnectionAndInput() {
        let app = XCUIApplication()
        launch(app)
        allowSystemAlerts(timeout: 12)
        waitForPairingScreenToGoAway(app)
        XCTAssertTrue(waitForConnection(app), "The app should connect automatically after pairing: \(statusText(app))")

        if UIDevice.current.userInterfaceIdiom == .pad {
            // iPad is the keyboard half: black screen with the keyboard ready.
            let keyboard = app.textViews["keyboard-input"]
            XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "iPad should present the keyboard sink")
            keyboard.tap()
            keyboard.typeText("Hi")
            XCTAssertFalse(app.otherElements["trackpad"].exists, "iPad should not show the touchpad")
        } else {
            // iPhone is the pointer half: full-screen touchpad.
            let trackpad = app.otherElements["trackpad"]
            XCTAssertTrue(trackpad.waitForExistence(timeout: 10), "iPhone should present the touchpad")
            trackpad.tap()
            let start = trackpad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            let end = trackpad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            start.press(forDuration: 0.05, thenDragTo: end)
            XCTAssertFalse(app.textViews["keyboard-input"].exists, "iPhone should not show the keyboard sink")
        }

        // Relaunching must reconnect silently: the pairing is remembered.
        app.terminate()
        launch(app)
        XCTAssertTrue(app.otherElements["trackpad"].waitForExistence(timeout: 10)
                      || app.textViews["keyboard-input"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["pairing-code"].exists, "A paired device should not ask for the code again")
        XCTAssertTrue(waitForConnection(app), "A paired device should reconnect automatically: \(statusText(app))")
    }

    func testUsbTakesPriorityOverWiFi() {
        let app = XCUIApplication()
        launch(app)
        allowSystemAlerts(timeout: 12)
        waitForPairingScreenToGoAway(app)
        XCTAssertTrue(waitForConnection(app, timeout: 25), "The app should connect")
        // The Mac fixture only opens the USB channel after pairing, so this
        // confirms the app switches from Wi-Fi to USB on its own.
        let deadline = Date().addingTimeInterval(30)
        var sawUSB = false
        while Date() < deadline {
            if statusText(app).contains("USB") { sawUSB = true; break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        XCTAssertTrue(sawUSB, "USB should take priority after pairing: \(statusText(app))")
    }
}
