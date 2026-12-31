import XCTest

@MainActor
final class FeatureTests: XCTestCase {
    private let password = "synthetic master password"
    private let app = XCUIApplication()
    private static let measuredTexts: Set = [
        "Excellent", "128 bits of entropy", "Copy", "Vault health", "0 items"
    ]
    private var findings: [String] = []

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)"]
    }

    func testCustomFieldsRecoveryResetAndDuress() throws {
        app.launch()
        startEmpty()
        let recoveryKey = createVault()
        addCardWithCustomFields()
        cardKeepsEveryField()
        scannerExplainsMissingCamera()
        resetAfterRecovery(recoveryKey)
        duressPasswordWipes()
    }

    func testDevicesAndAccessibility() throws {
        app.launch()
        startEmpty()
        _ = createVault()
        addCardWithCustomFields()
        try audit("vault")
        for index in 1...4 {
            app.openTab(index)
            if index == 2 {
                XCTAssertEqual(element("generated").label, "Password")
                XCTAssertFalse((element("generated").value as? String ?? "").isEmpty)
            }
            try audit("tab \(index)")
        }
        for section in ["appearance", "security", "autofill", "data", "language", "about"] {
            app.openSettings(section)
            try audit(section)
        }
        app.openSettings("sync")
        XCTAssertTrue(app.buttons["devices"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Tor is used when'")).firstMatch.exists)
        try audit("sync")
        app.buttons["devices"].tap()
        XCTAssertTrue(app.buttons["pairDevice"].waitForExistence(timeout: 5))
        try audit("devices")
        app.buttons["pairDevice"].tap()
        let shown = element("pairingQr").waitForExistence(timeout: 20)
        XCTAssertTrue(shown || app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'local network'")).firstMatch.exists)
        guard shown else { return XCTFail("needs a local network") }
        try audit("pairing")
        app.buttons["pairScan"].tap()
        type("https://example.com", into: element("scanText"))
        app.buttons["scanConfirm"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 5))
        app.buttons["pairShow"].tap()
        XCTAssertTrue(element("pairingQr").waitForExistence(timeout: 20))
        app.goBack()
        XCTAssertTrue(app.buttons["pairDevice"].waitForExistence(timeout: 5))
        wipe()
        XCTAssertEqual(findings, [])
    }

    func testIdentityKeyHistoryAndPasswordChange() {
        app.launch()
        startEmpty()
        _ = createVault()
        identityKeepsEveryField()
        keyKeepsEveryField()
        loginKeepsItsOldPassword()
        masterPasswordChanges()
        wipe()
    }

    func testCodeFromAPhoto() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["WAULT_PHOTO"] != nil, "needs a QR image in the photo library")
        app.launch()
        startEmpty()
        _ = createVault()
        app.openTab(1)
        app.buttons["importCodes"].tap()
        XCTAssertTrue(app.buttons["scanImage"].waitForExistence(timeout: 10))
        for newest in [true, false] where app.buttons["scanImage"].exists {
            app.buttons["scanImage"].tap()
            let photos = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo' AND identifier != 'photo'"))
            XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 30))
            (newest ? photos.element(boundBy: photos.count - 1) : photos.firstMatch).tap()
            if app.buttons["Add"].waitForExistence(timeout: 3) { app.buttons["Add"].tap() }
            _ = app.buttons["scanImage"].waitForNonExistence(timeout: 15)
        }
        XCTAssertFalse(app.buttons["scanImage"].exists)
        app.buttons["save"].tap()
        XCTAssertTrue(app.buttons["save"].waitForNonExistence(timeout: 10))
        let code = element("totp")
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        wipe()
    }

    func testTextGrowsToTheLargestSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        startEmpty()
        reveal(secure("newPassword"))
        _ = createVault()
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        for (tab, style, labels) in [
            (2, UIFont.TextStyle.caption1, ["Excellent"]), (2, .subheadline, ["Copy"]),
            (3, .title1, ["Vault health"]), (3, .footnote, ["0 items"])
        ] {
            app.openTab(tab)
            let line = UIFont.preferredFont(forTextStyle: style, compatibleWith: largest).lineHeight
            for label in labels {
                let shown = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
                let height = shown.map(\.frame.height).filter { $0 > 0 }.min() ?? 0
                XCTAssertGreaterThanOrEqual(height, line - 1, label)
            }
        }
        app.openTab(2)
        XCTAssertEqual(app.buttons["generatorPassword"].frame.height, app.buttons["generatorPassphrase"].frame.height, accuracy: 1)
        tabLabelsGrow()
        fieldLabelsStayClear()
        app.openTab(4)
        wipe()
    }

    private func tabLabelsGrow() {
        let capped = UITraitCollection(preferredContentSizeCategory: .accessibilityLarge)
        let line = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: capped).lineHeight
        for tab in ["tab.vault", "tab.authenticator"] {
            XCTAssertGreaterThanOrEqual(app.buttons[tab].frame.height, 40 + line - 1, tab)
        }
    }

    private func fieldLabelsStayClear() {
        app.openTab(0)
        app.create("Card")
        let field = app.textFields["title"]
        type("Bank", into: field)
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let label = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: largest).lineHeight
        let text = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: largest).lineHeight
        XCTAssertGreaterThanOrEqual(app.textFields["cardholder"].frame.minY - field.frame.maxY, label / 2)
        XCTAssertGreaterThanOrEqual(field.frame.height, text + label + 16 - 1)
        app.goBack()
        app.confirmDialog()
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 10))
    }

    private func addCardWithCustomFields() {
        app.create("Card")
        type("Bank", into: app.textFields["title"])
        let add = app.buttons["addCustomField"]
        reveal(add)
        add.tap()
        reveal(app.textFields["customName"])
        type("Branch", into: app.textFields["customName"])
        type("Kadikoy", into: element("customValue"))
        save(showing: "Bank")
    }

    private func cardKeepsEveryField() {
        row("Bank").tap()
        XCTAssertTrue(text("Kadikoy").waitForExistence(timeout: 5))
        app.buttons["edit"].tapWhenStill()
        type(" two", into: app.textFields["title"])
        reveal(app.switches["Hide the value"])
        app.switches["Hide the value"].tap()
        app.buttons["save"].tap()
        XCTAssertTrue(app.title("Bank two").waitForExistence(timeout: 10))
        XCTAssertTrue(text("Branch").exists)
        XCTAssertFalse(text("Kadikoy").exists)
        showList()
    }

    private func identityKeepsEveryField() {
        let values = [
            ("firstName", "Synthia"), ("lastName", "Example"), ("email", "synthia@example.com"), ("phone", "5550100"),
            ("addressLine1", "Test street 1"), ("addressLine2", "Flat 2"), ("city", "Testville"), ("postalCode", "00000"),
            ("country", "Nowhere"), ("nationalId", "N-0001"), ("passportNumber", "P-0001")
        ]
        app.create("Identity")
        type("Person", into: app.textFields["title"])
        for (field, value) in values {
            reveal(app.textFields[field])
            type(value, into: app.textFields[field])
        }
        save(showing: "Person")
        row("Person").tap()
        for (field, value) in values {
            guard field != "nationalId", field != "passportNumber" else { continue }
            reveal(text(value))
            XCTAssertTrue(text(value).exists, field)
        }
        XCTAssertFalse(text("N-0001").exists)
        let show = app.buttons["revealPassword.National ID"]
        reveal(show)
        show.tap()
        XCTAssertTrue(text("N-0001").waitForExistence(timeout: 5))
        app.buttons["edit"].tapWhenStill()
        reveal(app.textFields["city"])
        type(" two", into: app.textFields["city"])
        app.buttons["save"].tap()
        XCTAssertTrue(text("Testville two").waitForExistence(timeout: 10))
        showList()
    }

    private func keyKeepsEveryField() {
        app.create("SSH key")
        type("Server", into: app.textFields["title"])
        for (field, value) in [("privateKey", "synthetic private\nsecond line"), ("publicKey", "synthetic public"), ("fingerprint", "SHA256:synthetic")] {
            reveal(element(field))
            type(value, into: element(field))
        }
        save(showing: "Server")
        row("Server").tap()
        XCTAssertTrue(text("SHA256:synthetic").waitForExistence(timeout: 5))
        XCTAssertTrue(text("synthetic public").exists)
        XCTAssertFalse(text("synthetic private").exists)
        app.buttons["revealPassword.Private key"].tap()
        XCTAssertTrue(text("second line").waitForExistence(timeout: 5))
        showList()
    }

    private var history: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Password history'")).firstMatch
    }

    private func loginKeepsItsOldPassword() {
        app.create("Login")
        type("Site", into: app.textFields["title"])
        type("old-synthetic", into: secure("password"))
        save(showing: "Site")
        row("Site").tap()
        XCTAssertTrue(app.buttons["edit"].waitForExistence(timeout: 5))
        XCTAssertFalse(history.exists)
        app.buttons["edit"].tapWhenStill()
        type("-new", into: secure("password"))
        app.buttons["save"].tap()
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        let hidden = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'revealPassword.' AND identifier != 'revealPassword.Password'"))
        reveal(hidden.firstMatch)
        hidden.firstMatch.tap()
        XCTAssertTrue(text("old-synthetic").waitForExistence(timeout: 5))
        XCTAssertEqual(hidden.count, 0)
        showList()
    }

    private func masterPasswordChanges() {
        app.openSettings("security")
        app.buttons["changePassword"].tap()
        type("not the password", into: secure("currentPassword"))
        type(password + " two", into: secure("nextPassword"))
        type(password + " two", into: secure("confirmNext"))
        app.buttons["save"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 20))
        app.buttons["cancel"].tap()
        app.buttons["changePassword"].tap()
        type(password, into: secure("currentPassword"))
        type(password + " two", into: secure("nextPassword"))
        type(password + " two", into: secure("confirmNext"))
        app.buttons["save"].tap()
        XCTAssertTrue(secure("nextPassword").waitForNonExistence(timeout: 20))
        app.openTab(0)
        app.buttons["lockNow"].tapWhenStill()
        unlock(password)
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 20))
        unlock(password + " two")
        XCTAssertTrue(row("Site").waitForExistence(timeout: 20))
    }

    private func scannerExplainsMissingCamera() {
        app.openTab(1)
        app.buttons["addCode"].tap()
        app.buttons["scanSecret"].tap()
        XCTAssertTrue(app.staticTexts["scanNoCamera"].waitForExistence(timeout: 5))
        app.buttons["scanCancel"].tap()
        app.goBack()
        app.openTab(0)
    }

    private func resetAfterRecovery(_ key: String) {
        app.buttons["lockNow"].tapWhenStill()
        XCTAssertTrue(app.buttons["toggleRecovery"].waitForExistence(timeout: 10))
        app.buttons["toggleRecovery"].tap()
        type(key, into: element("recoveryKeyField"))
        app.buttons["unlock"].tap()
        XCTAssertTrue(secure("nextPassword").waitForExistence(timeout: 20))
        XCTAssertFalse(secure("currentPassword").exists)
        type(password + " two", into: secure("nextPassword"))
        type(password + " two", into: secure("confirmNext"))
        app.buttons["save"].tap()
        XCTAssertTrue(secure("nextPassword").waitForNonExistence(timeout: 20))
        app.buttons["lockNow"].tapWhenStill()
        unlock(password + " two")
        XCTAssertTrue(row("Bank two").waitForExistence(timeout: 20))
    }

    private func duressPasswordWipes() {
        app.openSettings("security")
        app.buttons["duressPassword"].tap()
        type(password + " two", into: secure("newDuress"))
        type(password + " two", into: secure("confirmDuress"))
        app.buttons["save"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 20))
        app.buttons["cancel"].tap()
        app.buttons["duressPassword"].tap()
        type("synthetic duress password", into: secure("newDuress"))
        type("synthetic duress password", into: secure("confirmDuress"))
        app.buttons["save"].tap()
        XCTAssertTrue(secure("newDuress").waitForNonExistence(timeout: 20))
        app.openTab(0)
        app.buttons["lockNow"].tapWhenStill()
        unlock("synthetic duress password")
        XCTAssertTrue(app.buttons["createVault"].waitForExistence(timeout: 20))
    }

    private func audit(_ place: String) throws {
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .trait, .dynamicType, .textClipped]) { issue in
            if issue.auditType == .textClipped, issue.element?.elementType == .searchField { return true }
            if issue.auditType == .dynamicType, let label = issue.element?.label, Self.measuredTexts.contains(label) { return true }
            if issue.auditType == .dynamicType, issue.element == nil, UIDevice.current.userInterfaceIdiom == .pad { return true }
            self.findings.append("\(place): \(issue.compactDescription) \(issue.element?.debugDescription.prefix(200) ?? "")")
            return true
        }
    }

    private func showList() {
        app.showList()
    }

    private func save(showing title: String) {
        app.buttons["save"].tap()
        XCTAssertTrue(app.title(title).waitForExistence(timeout: 10))
        app.showList()
        XCTAssertTrue(row(title).waitForExistence(timeout: 10))
    }

    private func startEmpty() {
        XCTAssertTrue(app.buttons["createVault"].waitForExistence(timeout: 20), "needs a simulator without a vault")
    }

    private func createVault() -> String {
        type(password, into: secure("newPassword"))
        type(password, into: secure("confirmPassword"))
        app.buttons["createVault"].tap()
        XCTAssertTrue(app.staticTexts["recoveryKey"].waitForExistence(timeout: 30))
        let key = (app.staticTexts["recoveryKey"].value as? String ?? "").replacingOccurrences(of: " ", with: "")
        XCTAssertFalse(key.isEmpty)
        app.buttons["recoverySaved"].tap()
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 10))
        return key
    }

    private func wipe() {
        app.openSettings("data")
        app.buttons["wipe"].tap()
        app.confirmDialog()
        XCTAssertTrue(app.buttons["createVault"].waitForExistence(timeout: 15))
    }

    private func unlock(_ value: String) {
        type(value, into: secure("masterPassword"))
        app.buttons["unlock"].tap()
    }

    private func reveal(_ element: XCUIElement) {
        for _ in 0..<8 where !element.isHittable { app.swipeUp(velocity: .slow) }
    }

    private func secure(_ identifier: String) -> XCUIElement { app.secureTextFields[identifier] }

    private func text(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", label, label)).firstMatch
    }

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
