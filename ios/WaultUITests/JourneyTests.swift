import XCTest

@MainActor
final class JourneyTests: XCTestCase {
    private let password = "synthetic master password"
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)"]
    }

    func testVaultJourney() throws {
        app.launch()
        createVault()
        addLogin()
        addAuthenticator()
        searchAndEdit()
        relaunchKeepsData()
        backgroundLocks()
        changeAutoLock()
        deleteItem()
        openLicences()
        wipe()
    }

    private func createVault() {
        type("short", into: secure("newPassword"))
        type("short", into: secure("confirmPassword"))
        app.buttons["createVault"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 5))
        type(String(password.dropFirst(5)) + "x", into: secure("newPassword"))
        app.buttons["createVault"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        type(password, into: secure("newPassword"))
        type(password, into: secure("confirmPassword"))
        app.buttons["createVault"].tap()
        XCTAssertTrue(app.staticTexts["recoveryKey"].waitForExistence(timeout: 30))
        app.buttons["recoverySaved"].tap()
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 10))
    }

    private func addLogin() {
        app.buttons["addItem"].tap()
        app.buttons["Login"].tap()
        XCTAssertFalse(app.buttons["save"].isEnabled)
        type("GitHub", into: app.textFields["title"])
        type("octocat", into: app.textFields["username"])
        app.buttons["openGenerator"].tap()
        XCTAssertTrue(app.buttons["useGenerated"].waitForExistence(timeout: 5))
        app.buttons["useGenerated"].tap()
        type("https://github.com", into: app.textFields["website"])
        app.buttons["save"].tap()
        XCTAssertTrue(row("GitHub").waitForExistence(timeout: 10))
    }

    private func addAuthenticator() {
        app.openTab(1)
        app.buttons["Import from another app"].tap()
        let field = element("importText")
        type("not a code", into: field)
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 5))
        app.buttons["cancel"].tap()
        app.buttons["Import from another app"].tap()
        type("otpauth://totp/Example:alice?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example", into: element("importText"))
        app.buttons["save"].tap()
        XCTAssertTrue(app.buttons["save"].waitForNonExistence(timeout: 5))
        app.buttons["cancel"].tap()
        XCTAssertTrue(element("totp").waitForExistence(timeout: 5))
        let value = element("totp").value as? String ?? ""
        XCTAssertNotNil(value.range(of: "^[0-9]{6},", options: .regularExpression), value)
    }

    private func searchAndEdit() {
        app.openTab(0)
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 2) { app.swipeDown() }
        type("octo", into: search)
        XCTAssertTrue(row("GitHub").waitForExistence(timeout: 5))
        XCTAssertFalse(row("Example (alice)").exists)
        row("GitHub").tap()
        app.buttons["edit"].tap()
        let title = app.textFields["title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        type(" Work", into: title)
        app.buttons["save"].tap()
        XCTAssertTrue(app.navigationBars["GitHub Work"].waitForExistence(timeout: 10))
        app.buttons["favorite"].tap()
    }

    private func relaunchKeepsData() {
        app.terminate()
        app.launch()
        XCTAssertTrue(secure("masterPassword").waitForExistence(timeout: 15))
        type("synthetic wrong password", into: secure("masterPassword"))
        app.buttons["unlock"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["error"].label.contains("4"))
        unlock()
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Fav'")).firstMatch.tap()
        XCTAssertTrue(row("GitHub Work").waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    private func backgroundLocks() {
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(secure("masterPassword").waitForExistence(timeout: 10))
        XCTAssertFalse(row("GitHub Work").exists)
        unlock()
    }

    private func changeAutoLock() {
        app.openTab(4)
        app.buttons["settingsAutoLock"].tap()
        app.buttons.matching(identifier: "5 minutes").firstMatch.tap()
        XCTAssertTrue(app.buttons["settingsAutoLock"].label.contains("5 minutes"))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["settingsAutoLock"].waitForExistence(timeout: 10))
        XCTAssertFalse(secure("masterPassword").exists)
    }

    private func deleteItem() {
        app.openTab(0)
        XCTAssertTrue(row("GitHub Work").waitForExistence(timeout: 5))
        row("GitHub Work").tap()
        app.buttons["delete"].tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 10))
        XCTAssertFalse(row("GitHub Work").exists)
        XCTAssertTrue(row("Example (alice)").exists)
    }

    private func openLicences() {
        app.openTab(4)
        reveal(app.buttons["licenses"])
        app.buttons["licenses"].tap()
        XCTAssertTrue(row("Stade Core").waitForExistence(timeout: 10))
        row("Stade Core").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'GNU GENERAL PUBLIC LICENSE'")).firstMatch.waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    private func wipe() {
        reveal(app.buttons["wipe"])
        app.buttons["wipe"].tap()
        app.alerts.buttons["Destroy the vault"].tap()
        XCTAssertTrue(app.buttons["createVault"].waitForExistence(timeout: 15))
    }

    private func unlock() {
        type(password, into: secure("masterPassword"))
        app.buttons["unlock"].tap()
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 20))
    }

    private func reveal(_ element: XCUIElement) {
        for _ in 0..<8 where !element.isHittable { app.swipeUp() }
    }

    private func secure(_ identifier: String) -> XCUIElement { app.secureTextFields[identifier] }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func row(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func type(_ text: String, into element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        element.tap()
        element.typeText(text)
    }
}
