import XCTest

@MainActor
final class HostAssistedTests: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let password = "synthetic assisted password"
    private var host = ""

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipIf(ProcessInfo.processInfo.environment["WAULT_HOST"] == nil, "run tools/run-assisted-tests.sh")
        host = ProcessInfo.processInfo.environment["WAULT_HOST"] ?? ""
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        type(password, into: app.secureTextFields["newPassword"])
        type(password, into: app.secureTextFields["confirmPassword"])
        app.buttons["createVault"].tap()
        XCTAssertTrue(app.buttons["recoverySaved"].waitForExistence(timeout: 30))
        app.buttons["recoverySaved"].tap()
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 10))
    }

    func testFaceUnlocksTheVault() throws {
        app.openSettings("security")
        let toggle = app.switches["biometrics"].firstMatch
        for _ in 0..<8 where !toggle.isHittable { app.swipeUp(velocity: .slow) }
        (toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle).tap()
        type(password, into: app.secureTextFields["biometricPassword"])
        app.buttons["save"].tap()
        tapInSystemPrompt(["Allow", "OK", "İzin Ver", "Tamam"], timeout: 5)
        if app.staticTexts["error"].waitForExistence(timeout: 3) {
            app.buttons["save"].tap()
        }
        try ask("match")
        XCTAssertTrue(app.secureTextFields["biometricPassword"].waitForNonExistence(timeout: 30))
        app.openTab(0)

        app.buttons["lockNow"].tapWhenStill()
        XCTAssertTrue(app.buttons["biometricUnlock"].waitForExistence(timeout: 10))
        app.buttons["biometricUnlock"].tap()
        try ask("nomatch")
        XCTAssertFalse(app.buttons["addItem"].waitForExistence(timeout: 3))
        tapInSystemPrompt(["Cancel", "Vazgeç"], timeout: 10)
        XCTAssertTrue(app.buttons["biometricUnlock"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["addItem"].exists)

        app.buttons["biometricUnlock"].tap()
        try ask("match")
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 30))
    }

    func testPasswordsFromAFile() {
        app.openSettings("data")
        let importing = app.buttons["importPasswords"]
        for _ in 0..<8 where !importing.isHittable { app.swipeUp(velocity: .slow) }
        importing.tap()
        let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'wault-sample'")).firstMatch
        if !file.waitForExistence(timeout: 15) {
            app.tabBars.buttons["Browse"].firstMatch.tap()
            if !file.waitForExistence(timeout: 5) {
                app.cells.matching(NSPredicate(format: "label BEGINSWITH 'On My'")).firstMatch.tap()
            }
        }
        XCTAssertTrue(file.waitForExistence(timeout: 15))
        file.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Bitwarden' AND label CONTAINS '1 item'")).firstMatch.waitForExistence(timeout: 15))
        app.buttons["save"].tap()
        XCTAssertTrue(importing.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '1 item imported'")).firstMatch.waitForExistence(timeout: 15))
        app.openTab(0)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sample site'")).firstMatch.waitForExistence(timeout: 10))
    }

    private func tapInSystemPrompt(_ names: [String], timeout: TimeInterval) {
        let button = springboard.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
        if button.waitForExistence(timeout: timeout) { button.tap() }
    }

    private func ask(_ request: String) throws {
        Thread.sleep(forTimeInterval: 2)
        let file = URL(fileURLWithPath: host).appendingPathComponent(request)
        try Data().write(to: file)
        for _ in 0..<100 where FileManager.default.fileExists(atPath: file.path) { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    private func type(_ text: String, into element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 20))
        element.tap()
        element.typeText(text)
    }
}
