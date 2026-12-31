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

    func testLeavingTheFirstPairingShowsTheRecoveryKey() {
        app.launch()
        type(password, into: secure("newPassword"))
        type(password, into: secure("confirmPassword"))
        app.buttons["joinVault"].tap()
        XCTAssertTrue(app.buttons["back"].waitForExistence(timeout: 30))
        app.buttons["back"].tap()
        XCTAssertTrue(app.staticTexts["recoveryKey"].waitForExistence(timeout: 10))
        app.buttons["recoverySaved"].tap()
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 10))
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
        app.create("Login")
        XCTAssertFalse(app.buttons["save"].isEnabled)
        type("GitHub", into: app.textFields["title"])
        type("octocat", into: app.textFields["username"])
        app.buttons["openGenerator"].tap()
        XCTAssertFalse((app.secureTextFields["password"].value as? String ?? "").isEmpty)
        for _ in 0..<8 where !app.textFields["website"].isHittable { app.swipeUp(velocity: .slow) }
        type("https://github.com", into: app.textFields["website"])
        app.buttons["save"].tap()
        XCTAssertTrue(app.title("GitHub").waitForExistence(timeout: 10))
        app.showList()
        XCTAssertTrue(row("GitHub").waitForExistence(timeout: 10))
    }

    private func addAuthenticator() {
        app.openTab(1)
        app.buttons["importCodes"].tap()
        let field = element("importText")
        type("not a code", into: field)
        app.buttons["importConfirm"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 5))
        app.buttons["cancel"].tap()
        app.buttons["importCodes"].tap()
        type("otpauth://totp/Example:alice?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example", into: element("importText"))
        app.buttons["importConfirm"].tap()
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 5))
        app.buttons["save"].tap()
        XCTAssertTrue(app.buttons["save"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("totp").waitForExistence(timeout: 5))
        let value = element("totp").value as? String ?? ""
        XCTAssertNotNil(value.range(of: "^[0-9]{6},", options: .regularExpression), value)
    }

    private func searchAndEdit() {
        app.openTab(0)
        app.buttons["search"].tap()
        type("octo", into: app.textFields["searchField"])
        XCTAssertTrue(row("GitHub").waitForExistence(timeout: 5))
        XCTAssertFalse(row("Example (alice)").exists)
        row("GitHub").tap()
        app.buttons["edit"].tapWhenStill()
        let title = app.textFields["title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        type(" Work", into: title)
        app.buttons["save"].tap()
        XCTAssertTrue(app.title("GitHub Work").waitForExistence(timeout: 10))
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
        app.goBack()
    }

    private func backgroundLocks() {
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(secure("masterPassword").waitForExistence(timeout: 10))
        XCTAssertFalse(row("GitHub Work").exists)
        unlock()
    }

    private func changeAutoLock() {
        app.openSettings("security")
        app.buttons["settingsAutoLock"].tap()
        app.buttons.matching(identifier: "5 minutes").firstMatch.tap()
        XCTAssertTrue(app.buttons["settingsAutoLock"].label.contains("5 minutes"))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["settingsAutoLock"].waitForExistence(timeout: 10))
        XCTAssertFalse(secure("masterPassword").exists)
    }

    private func deleteItem() {
        app.showList()
        XCTAssertTrue(row("GitHub Work").waitForExistence(timeout: 5))
        row("GitHub Work").tap()
        app.buttons["delete"].tapWhenStill()
        app.confirmDialog()
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 10))
        XCTAssertFalse(row("GitHub Work").exists)
        XCTAssertTrue(row("Example (alice)").exists)
    }

    private func openLicences() {
        app.openSettings("about")
        reveal(app.buttons["licenses"])
        app.buttons["licenses"].tap()
        XCTAssertTrue(row("Stade Core").waitForExistence(timeout: 10))
        row("Stade Core").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'GNU GENERAL PUBLIC LICENSE'")).firstMatch.waitForExistence(timeout: 10))
        app.goBack()
        app.goBack()
    }

    private func wipe() {
        app.openSettings("data")
        reveal(app.buttons["wipe"])
        app.buttons["wipe"].tap()
        app.confirmDialog()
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
