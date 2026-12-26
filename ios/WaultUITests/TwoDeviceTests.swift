import CoreImage
import XCTest

@MainActor
final class TwoDeviceTests: XCTestCase {
    private let password = "synthetic master password"
    private let app = XCUIApplication()
    private var exchange = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)"]
    }

    func testTwoAppsPairSyncRevokeAndPairAgain() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["WAULT_EXCHANGE"], let role = environment["WAULT_ROLE"] else {
            throw XCTSkip("needs a second simulator")
        }
        exchange = URL(fileURLWithPath: directory)
        app.launch()
        createVault()
        if role == "host" { try host() } else { try join() }
        wipe()
    }

    private func host() throws {
        addFolder("Shared")
        addNote("From host")
        try offerAndVerify("first")
        try put("paired-host")
        try waitForPeer("item-joiner")
        app.openTab(0)
        XCTAssertTrue(row("From joiner").waitForExistence(timeout: 60))
        openDevices()
        app.buttons["device"].firstMatch.tap()
        XCTAssertTrue(app.buttons["revokeDevice"].waitForExistence(timeout: 10))
        app.buttons["revokeDevice"].tap()
        app.alerts.buttons["Revoke"].tap()
        XCTAssertTrue(app.buttons["revokeDevice"].waitForNonExistence(timeout: 30))
        XCTAssertTrue(deviceRow("Access revoked").waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.openTab(0)
        addNote("While away")
        try put("revoked")
        try waitForPeer("refused")
        openPairing()
        try offerAndVerify("second", opens: false)
        XCTAssertFalse(deviceRow("Access revoked").exists)
        try waitForPeer("caught-up")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        try put("finished-host")
        try waitForPeer("finished-joiner")
    }

    private func join() throws {
        openDevices()
        try scanAndApprove("first")
        try waitForPeer("paired-host")
        syncUntil("From host")
        XCTAssertTrue(app.staticTexts["Shared"].firstMatch.waitForExistence(timeout: 10) || row("Shared").exists)
        addNote("From joiner")
        openDevices()
        app.buttons["syncNow"].tap()
        XCTAssertTrue(deviceRow("Last synced").waitForExistence(timeout: 30))
        try put("item-joiner")
        try waitForPeer("revoked")
        app.buttons["syncNow"].tap()
        Thread.sleep(forTimeInterval: 12)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.openTab(0)
        XCTAssertTrue(row("From host").exists)
        XCTAssertFalse(row("While away").exists)
        try put("refused")
        openDevices()
        try scanAndApprove("second")
        syncUntil("While away")
        XCTAssertTrue(row("From joiner").exists)
        try put("caught-up")
        try waitForPeer("finished-host")
        try put("finished-joiner")
    }

    private func offerAndVerify(_ step: String, opens: Bool = true) throws {
        if opens { openPairing() }
        let picture = element("pairingQr")
        XCTAssertTrue(picture.waitForExistence(timeout: 30))
        try put("\(step)-offer", try XCTUnwrap(decode(picture)))
        XCTAssertTrue(element("pairCode").waitForExistence(timeout: 120))
        type(try waitForPeer("\(step)-code"), into: element("pairCode"))
        app.buttons["pairVerify"].tap()
        XCTAssertTrue(text("Paired").waitForExistence(timeout: 60))
        app.buttons["cancel"].tap()
        XCTAssertTrue(app.buttons["pairShow"].waitForExistence(timeout: 10))
    }

    private func openPairing() {
        openDevices()
        app.buttons["pairShow"].tap()
    }

    private func scanAndApprove(_ step: String) throws {
        let offer = try waitForPeer("\(step)-offer")
        app.buttons["pairScan"].tap()
        type(offer, into: element("scanText"))
        app.buttons["scanConfirm"].tap()
        let code = element("pairingCode")
        XCTAssertTrue(code.waitForExistence(timeout: 60))
        try put("\(step)-code", code.label.replacingOccurrences(of: " ", with: ""))
        app.buttons["pairApprove"].tap()
        XCTAssertTrue(text("Paired").waitForExistence(timeout: 90))
        app.buttons["cancel"].tap()
        XCTAssertTrue(app.buttons["syncNow"].waitForExistence(timeout: 10))
    }

    private func syncUntil(_ title: String) {
        for _ in 0..<8 {
            if app.buttons["syncNow"].exists {
                app.buttons["syncNow"].tap()
                Thread.sleep(forTimeInterval: 3)
                app.navigationBars.buttons.element(boundBy: 0).tap()
            }
            app.openTab(0)
            if row(title).waitForExistence(timeout: 5) { return }
            openDevices()
        }
        XCTFail("never received \(title)")
    }

    private func decode(_ element: XCUIElement) -> String? {
        guard let image = CIImage(image: element.screenshot().image),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        else { return nil }
        for scale in [1.0, 2.0, 0.5] {
            let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            if let code = detector.features(in: scaled).compactMap({ ($0 as? CIQRCodeFeature)?.messageString }).first { return code }
        }
        return nil
    }

    private func put(_ name: String, _ text: String = "1") throws {
        try Data(text.utf8).write(to: exchange.appendingPathComponent(name), options: .atomic)
    }

    @discardableResult private func waitForPeer(_ name: String) throws -> String {
        let file = exchange.appendingPathComponent(name)
        for _ in 0..<720 {
            if let data = try? Data(contentsOf: file), !data.isEmpty { return String(decoding: data, as: UTF8.self) }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("the other simulator never wrote \(name)")
        return ""
    }

    private func createVault() {
        XCTAssertTrue(app.buttons["createVault"].waitForExistence(timeout: 30), "needs a simulator without a vault")
        type(password, into: app.secureTextFields["newPassword"])
        type(password, into: app.secureTextFields["confirmPassword"])
        app.buttons["createVault"].tap()
        XCTAssertTrue(app.buttons["recoverySaved"].waitForExistence(timeout: 40))
        app.buttons["recoverySaved"].tap()
        XCTAssertTrue(app.buttons["addItem"].waitForExistence(timeout: 10))
    }

    private func addFolder(_ name: String) {
        choose("New folder", opening: app.textFields["folderName"])
        type(name, into: app.textFields["folderName"])
        save()
    }

    private func addNote(_ title: String) {
        choose("Secure note", opening: app.textFields["title"])
        type(title, into: app.textFields["title"])
        save()
    }

    private func choose(_ kind: String, opening field: XCUIElement) {
        for _ in 0..<3 {
            if !app.buttons[kind].exists { app.buttons["addItem"].tap() }
            guard app.buttons[kind].waitForExistence(timeout: 10) else { continue }
            app.buttons[kind].tap()
            if field.waitForExistence(timeout: 10) { return }
        }
        XCTFail("the editor for \(kind) never opened")
    }

    private func save() {
        app.buttons["save"].tap()
        XCTAssertTrue(app.buttons["save"].waitForNonExistence(timeout: 20))
    }

    private func openDevices() {
        app.openTab(4)
        if !app.buttons["pairShow"].exists {
            reveal(app.buttons["devices"])
            app.buttons["devices"].tap()
        }
        XCTAssertTrue(app.buttons["pairShow"].waitForExistence(timeout: 10))
    }

    private func wipe() {
        app.openTab(4)
        if app.buttons["pairShow"].exists { app.navigationBars.buttons.element(boundBy: 0).tap() }
        reveal(app.buttons["wipe"])
        app.buttons["wipe"].tap()
        app.alerts.buttons["Destroy the vault"].tap()
        XCTAssertTrue(app.buttons["createVault"].waitForExistence(timeout: 15))
    }

    private func deviceRow(_ status: String) -> XCUIElement {
        app.buttons.matching(identifier: "device").matching(NSPredicate(format: "label CONTAINS %@", status)).firstMatch
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func text(_ label: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    }

    private func row(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func reveal(_ element: XCUIElement) {
        for _ in 0..<8 where !element.isHittable { app.swipeUp(velocity: .slow) }
    }

    private func type(_ text: String, into element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 20))
        element.tap()
        element.typeText(text)
    }
}
