import XCTest

extension XCUIApplication {
    func openTab(_ index: Int) {
        if tabBars.buttons.count > 0 {
            tabBars.buttons.element(boundBy: index).tap()
            return
        }
        let names = [["Vault", "Kasa"], ["2FA", "2AD"], ["Generator", "Üretici"], ["Health", "Sağlık"], ["Settings", "Ayarlar"]][index]
        buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch.tap()
    }
}
