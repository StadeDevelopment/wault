import Foundation
import StadeCrypto
import Testing
import WaultKit

@MainActor
@Suite("AutoFill", .serialized)
struct AutoFillModelTests {
    private let password = "synthetic master password"
    private let biometrics = MemoryBiometricVault()
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wault-" + UUID().uuidString)

    private func prepare(duress: String? = nil, biometric: Bool = false) async throws {
        let session = try VaultSession(directory: directory, deviceLabel: "Test")
        _ = try await session.create(password)
        for (title, uri, secret) in [("Örnek", "https://login.example.com/a", "bir"), ("Other", "https://other.example", "iki"), ("Empty", "https://example.com", "")] {
            try await session.createItem(.login(LoginContent(title: title, username: "ada", password: secret, uris: [MatchableUri(uri: uri)])))
        }
        try await session.createItem(.note(NoteContent(title: "example.com")))
        if let duress { _ = try await session.setDuressPassword(duress) }
        if biometric { try await session.setBiometricUnlock(true) }
        try await session.close()
    }

    private func model(_ services: [String] = ["example.com"]) -> AutoFillModel {
        AutoFillModel(services: services, directory: directory, biometrics: biometrics, language: .english)
    }

    @Test func withoutAVaultNothingIsCreated() async {
        for target in [directory, nil] {
            let model = AutoFillModel(services: [], directory: target, biometrics: biometrics)
            await model.open()
            #expect(model.stage == .noVault)
        }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func offersMatchingLoginsAfterUnlock() async throws {
        try await prepare()
        let model = model()
        await model.open()
        #expect(model.stage == .locked)
        #expect(model.logins.isEmpty)
        await model.unlock("synthetic wrong password")
        #expect(model.message == .wrongPassword(remaining: 4))
        await model.unlock(password)
        #expect(model.stage == .unlocked)
        #expect(Set(model.logins.map(\.title)) == ["Örnek", "Other"])
        #expect(model.matches.map(\.title) == ["Örnek"])
        #expect(model.credential(for: model.matches[0]) == .init(user: "ada", password: "bir"))
        let item = model.matches[0]
        await model.close()
        #expect(model.logins.isEmpty)
        #expect(model.credential(for: item) == nil)
    }

    @Test func unlocksWithBiometricsOnlyWhenEnabled() async throws {
        try await prepare(biometric: true)
        var bytes = Data(password.utf8)
        _ = await biometrics.enroll(SecretBytes(consuming: &bytes), reason: "")
        let model = model()
        await model.open()
        #expect(model.canUseBiometrics)
        await model.unlockWithBiometrics()
        #expect(model.stage == .unlocked)
    }

    @Test func aDuressPasswordWipesTheSyntheticVault() async throws {
        try await prepare(duress: "synthetic duress password")
        let model = model()
        await model.open()
        await model.unlock("synthetic duress password")
        #expect(model.stage == .noVault)
        #expect(!VaultSession.vaultExists(in: directory))
        #expect(!biometrics.holdsSecret())
    }
}

private extension LoginContent {
    init(title: String, username: String = "", password: String = "", uris: [MatchableUri] = []) {
        self.init(title: title)
        self.username = username
        self.password = password
        self.uris = uris
    }
}
