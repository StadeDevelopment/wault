import XCTest

extension XCUIApplication {
    func openTab(_ index: Int) {
        let tab = buttons[["tab.vault", "tab.authenticator", "tab.generator", "tab.health", "tab.settings"][index]]
        for _ in 0..<5 where !tab.isHittable && buttons["back"].firstMatch.exists { goBack() }
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    func openSettings(_ section: String) {
        openTab(4)
        let row = buttons["settings.\(section)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let bar = buttons["tab.settings"].frame
        for _ in 0..<8 where !row.isHittable || row.frame.maxY > bar.minY { swipeUp(velocity: .slow) }
        row.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5) || buttons["back"].firstMatch.exists)
    }

    func goBack() {
        buttons["back"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.6)
    }

    func showList() {
        openTab(0)
        if !buttons["addItem"].waitForExistence(timeout: 5) { goBack() }
        XCTAssertTrue(buttons["addItem"].waitForExistence(timeout: 10))
    }

    func create(_ kind: String) {
        let choice = buttons[kind]
        XCTAssertFalse(choice.isHittable, "\(kind) is offered before the menu opens")
        buttons["addItem"].tap()
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: choice)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 5), .completed, "\(kind) never became tappable")
        choice.tap()
    }

    func title(_ name: String) -> XCUIElement {
        staticTexts.matching(identifier: "screenTitle").matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    func confirmDialog() {
        XCTAssertTrue(buttons["dialogConfirm"].waitForExistence(timeout: 5))
        buttons["dialogConfirm"].tap()
    }
}

extension XCUIElement {
    func tapWhenStill() {
        XCTAssertTrue(waitForExistence(timeout: 5))
        var previous = frame
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.1)
            let current = frame
            if current == previous { break }
            previous = current
        }
        tap()
    }
}
