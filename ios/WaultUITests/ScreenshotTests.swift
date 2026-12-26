import XCTest

@MainActor
final class ScreenshotTests: XCTestCase {
    private let password = "synthetic master password"
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testMainScreens() throws {
        launch("en")
        XCTAssertTrue(app.buttons["createVault"].waitForExistence(timeout: 15))
        capture("en-light-onboarding")
        launch("tr")
        capture("tr-light-onboarding")
        launch("tr", theme: "dark")
        capture("tr-dark-onboarding")
        launch("en")
        type(password, into: app.secureTextFields["newPassword"])
        type(password, into: app.secureTextFields["confirmPassword"])
        app.buttons["createVault"].tap()
        XCTAssertTrue(app.buttons["recoverySaved"].waitForExistence(timeout: 30))
        app.buttons["recoverySaved"].tap()
        populate()
        for language in ["en", "tr"] {
            for theme in ["light", "dark"] {
                launch(language, theme: theme)
                tour(language + "-" + theme + "-")
            }
        }
        launch("tr", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        tour("tr-large-text-")
        reveal(app.buttons["wipe"])
        app.buttons["wipe"].tap()
        app.alerts.buttons["Kasayı yok et"].tap()
        XCTAssertTrue(app.buttons["createVault"].waitForExistence(timeout: 15))
    }

    func testNewScreens() throws {
        launch("en")
        createAndPopulate()
        for (language, theme) in [("en", "light"), ("tr", "light"), ("tr", "dark")] {
            launch(language, theme: theme)
            unlock()
            features(language + "-" + theme + "-")
        }
        launch("tr", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        unlock()
        features("tr-largest-text-")
        wipe()
    }

    func testTabletLayout() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        launch("en")
        createAndPopulate()
        for (language, theme) in [("en", "light"), ("tr", "dark")] {
            launch(language, theme: theme)
            unlock()
            for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
                XCUIDevice.shared.orientation = orientation
                let prefix = "ipad-\(language)-\(theme)-\(orientation == .portrait ? "portrait" : "landscape")-"
                if !row("GitHub").waitForExistence(timeout: 5) { app.navigationBars.buttons.element(boundBy: 0).tap() }
                row("GitHub").tap()
                XCTAssertTrue(app.buttons["edit"].waitForExistence(timeout: 5))
                if orientation == .landscapeLeft { XCTAssertTrue(row("Mail").isHittable) }
                capture(prefix + "vault")
                for (index, name) in [(1, "codes"), (2, "generator"), (3, "health"), (4, "settings")] {
                    app.openTab(index)
                    capture(prefix + name)
                }
                app.openTab(0)
            }
        }
        XCUIDevice.shared.orientation = .portrait
        launch("tr")
        unlock()
        wipe()
    }

    private func createAndPopulate() {
        type(password, into: app.secureTextFields["newPassword"])
        type(password, into: app.secureTextFields["confirmPassword"])
        app.buttons["createVault"].tap()
        XCTAssertTrue(app.buttons["recoverySaved"].waitForExistence(timeout: 30))
        app.buttons["recoverySaved"].tap()
        populate()
        app.openTab(0)
        add("Card") {
            type("Kart", into: app.textFields["title"])
            reveal(app.buttons["addCustomField"])
            app.buttons["addCustomField"].tap()
            reveal(app.textFields["customName"])
            type("Şube", into: app.textFields["customName"])
            type("Kadıköy", into: app.descendants(matching: .any).matching(identifier: "customValue").firstMatch)
        }
    }

    private func features(_ prefix: String) {
        reveal(row("Kart"))
        row("Kart").tap()
        XCTAssertTrue(app.buttons["edit"].waitForExistence(timeout: 5))
        capture(prefix + "card")
        app.buttons["edit"].tap()
        reveal(app.buttons["customOptions"])
        capture(prefix + "custom-fields")
        app.buttons["cancel"].tap()
        app.openTab(4)
        reveal(app.buttons["duressPassword"])
        app.buttons["duressPassword"].tap()
        XCTAssertTrue(app.secureTextFields["newDuress"].waitForExistence(timeout: 5))
        capture(prefix + "duress")
        app.buttons["cancel"].tap()
        reveal(app.buttons["devices"])
        capture(prefix + "settings-devices")
        app.buttons["devices"].tap()
        XCTAssertTrue(app.buttons["pairScan"].waitForExistence(timeout: 5))
        capture(prefix + "devices")
        reveal(app.buttons["pairScan"])
        app.buttons["pairScan"].tap()
        XCTAssertTrue(app.buttons["scanCancel"].waitForExistence(timeout: 5))
        capture(prefix + "scan")
        app.buttons["scanCancel"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.buttons["importPasswords"])
        app.buttons["importPasswords"].tap()
        XCTAssertTrue(app.buttons["importFile"].waitForExistence(timeout: 5))
        capture(prefix + "import")
        app.buttons["cancel"].tap()
        if prefix.contains("largest") {
            for (index, name) in [(0, "vault"), (1, "codes"), (2, "generator"), (3, "health")] {
                app.openTab(index)
                capture(prefix + name)
            }
        }
    }

    private func unlock() {
        XCTAssertTrue(app.secureTextFields["masterPassword"].waitForExistence(timeout: 15))
        type(password, into: app.secureTextFields["masterPassword"])
        app.buttons["unlock"].tap()
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 20))
    }

    private func wipe() {
        app.openTab(4)
        reveal(app.buttons["wipe"])
        app.buttons["wipe"].tap()
        app.alerts.buttons["Kasayı yok et"].tap()
        XCTAssertTrue(app.buttons["createVault"].waitForExistence(timeout: 15))
    }

    private func row(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func populate() {
        add("New folder") {
            type("Banka", into: app.textFields["folderName"])
        }
        let logins = [("GitHub", "octocat", "password1"), ("Örnek Banka", "synthetic@example.com", "password1"), ("Mail", "synthetic", "")]
        for (title, username, secret) in logins {
            add("Login") {
                type(title, into: app.textFields["title"])
                type(username, into: app.textFields["username"])
                if secret.isEmpty {
                    app.buttons["openGenerator"].tap()
                    app.buttons["useGenerated"].tap()
                } else {
                    type(secret, into: app.secureTextFields["password"])
                }
                type("https://github.com", into: app.textFields["website"])
            }
        }
        add("Secure note") {
            type("Kiler listesi", into: app.textFields["title"])
        }
        app.openTab(1)
        app.buttons["Import from another app"].firstMatch.tap()
        let codes = ["GitHub:octocat", "Örnek Banka:synthetic", "Mail:synthetic"].map {
            "otpauth://totp/\($0)?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        }
        type(codes.joined(separator: "\n"), into: app.descendants(matching: .any).matching(identifier: "importText").firstMatch)
        app.buttons["save"].tap()
        XCTAssertTrue(app.buttons["save"].waitForNonExistence(timeout: 5))
        app.buttons["cancel"].tap()
    }

    private func tour(_ prefix: String) {
        XCTAssertTrue(app.secureTextFields["masterPassword"].waitForExistence(timeout: 15))
        capture(prefix + "lock")
        type(password, into: app.secureTextFields["masterPassword"])
        app.buttons["unlock"].tap()
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 20))
        capture(prefix + "vault")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'GitHub'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["edit"].waitForExistence(timeout: 5))
        capture(prefix + "item")
        app.buttons["edit"].tap()
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 5))
        capture(prefix + "editor")
        app.buttons["cancel"].tap()
        for (index, name) in [(1, "codes"), (2, "generator"), (3, "health"), (4, "settings")] {
            app.openTab(index)
            capture(prefix + name)
        }
        reveal(app.buttons["wipe"])
        capture(prefix + "settings-about")
        app.buttons["licenses"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Stade Core'")).firstMatch.waitForExistence(timeout: 10))
        capture(prefix + "licences")
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    private func add(_ kind: String, _ fill: () -> Void) {
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 10))
        app.buttons["addItem"].tap()
        app.buttons[kind].tap()
        fill()
        app.buttons["save"].tap()
        XCTAssertTrue(app.buttons["save"].waitForNonExistence(timeout: 10))
    }

    private func launch(_ language: String, theme: String = "light", extra: [String] = []) {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-ui.themeMode", theme] + extra
        app.launch()
    }

    private func reveal(_ element: XCUIElement) {
        for _ in 0..<12 where !element.isHittable { app.swipeUp(velocity: .slow) }
    }

    private func capture(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func type(_ text: String, into element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        element.tap()
        element.typeText(text)
    }
}
