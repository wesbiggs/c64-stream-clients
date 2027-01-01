import XCTest

/// Runs the app against tools/fake_ultimate.py on this Mac, on port 8064, and asks that what arrived.
final class C64TouchUITests: XCTestCase {
    private static let address = "127.0.0.1:8064"
    private var app: XCUIApplication!

    private struct Told: Decodable {
        let log: [String]
        let streams: [String]
    }

    private func told() throws -> Told {
        try JSONDecoder().decode(Told.self, from: Data(contentsOf: URL(string: "http://\(Self.address)/test")!))
    }

    /// The first thing that arrives after `before` entries and fits.
    private func arrived(after before: Int, _ what: String, where fits: (String) -> Bool) throws {
        let end = Date().addingTimeInterval(8)
        var log: [String] = []
        while Date() < end {
            log = Array(try told().log.dropFirst(before))
            if log.contains(where: fits) { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTFail("\(what) didn't arrive, but \(log)")
    }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func open(_ orientation: UIDeviceOrientation) throws -> XCUIElement {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = orientation
        app = XCUIApplication()
        app.launchArguments = ["-connect", Self.address]
        app.launch()
        let picture = app.descendants(matching: .any)["picture"].firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 20))
        let end = Date().addingTimeInterval(15)
        while app.staticTexts["Connecting to \(Self.address)"].exists, Date() < end { Thread.sleep(forTimeInterval: 0.2) }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(try told().streams, ["audio", "video"])
        return picture
    }

    /// By its place: XCTest's own tap() takes a menu's button above the Metal picture for hidden.
    private func press(_ button: String) {
        let element = app.buttons[button].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5), button)
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    func testTouchLandsUnderTheFinger() throws {
        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            let picture = try open(orientation)
            let before = try told().log.count
            // The middle of the picture is the middle of the C64's screen
            picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            try arrived(after: before, "a touch at 160,100") { entry in
                guard entry.hasPrefix("mouse press left at ") else { return false }
                let at = entry.dropFirst(20).split(separator: ",").compactMap { Int($0) }
                return abs(at[0] - 160) <= 2 && abs(at[1] - 100) <= 2
            }
            keep("touch-\(name)")
            app.terminate()
        }
    }

    func testJoystickAndKeyboard() throws {
        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            _ = try open(orientation)
            press("mode")
            press("Joystick")
            let stick = app.descendants(matching: .any)["stick"].firstMatch
            XCTAssertTrue(stick.waitForExistence(timeout: 5))
            var before = try told().log.count
            stick.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 45, dy: 0)).press(forDuration: 0.3)
            try arrived(after: before, "right") { $0 == "joystick press right port 2" }
            try arrived(after: before, "right let go") { $0 == "joystick release right port 2" }
            app.descendants(matching: .any)["fire"].firstMatch.press(forDuration: 0.2)
            try arrived(after: before, "fire") { $0 == "joystick press fire port 2" }
            keep("joystick-\(name)")

            press("keyboard")
            let key = app.descendants(matching: .any)["key A"].firstMatch
            XCTAssertTrue(key.waitForExistence(timeout: 5))
            for corner in ["key ←", "key DEL", "key F1", "key space", "key ▶"] {
                let frame = app.descendants(matching: .any)[corner].firstMatch.frame
                XCTAssertTrue(app.frame.contains(frame), "\(corner) is off the screen in \(name): \(frame)")
            }
            before = try told().log.count
            key.press(forDuration: 0.1)
            try arrived(after: before, "A") { $0 == "keyboard press a" }
            app.descendants(matching: .any)["key SHIFT"].firstMatch.press(forDuration: 0.1)
            app.descendants(matching: .any)["key \""].firstMatch.press(forDuration: 0.1)
            try arrived(after: before, "a quote") { $0 == "keyboard press left_shift+2" }
            keep("keyboard-\(name)")
            app.terminate()
        }
    }

    func testDevices() {
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["Add by address"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["Add by address"].firstMatch.tap()
        let address = app.textFields["Address, such as c64.local"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText(Self.address)
        app.buttons["Check the connection"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Found: stand-in"].waitForExistence(timeout: 10))
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["stand-in"].firstMatch.waitForExistence(timeout: 5))
        keep("devices")
    }
}
