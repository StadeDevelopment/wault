import Foundation
import StadeCrypto
import StadeSecurity
import Testing
import WaultKit
@testable import Wault

final class MemoryBiometricVault: BiometricVault, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?

    func availability() -> BiometricAvailability { .ready(.faceID) }
    func holdsSecret() -> Bool { lock.withLock { stored != nil } }
    func enroll(_ secret: SecretBytes, reason: String) async -> BiometricEnrollment {
        lock.withLock { stored = try? secret.withData { Data($0) } }
        return .enrolled
    }
    func retrieve(reason: String) async -> BiometricOutcome {
        guard var copy = lock.withLock({ stored }) else { return .invalidated }
        return .success(SecretBytes(consuming: &copy))
    }
    func clear() -> Bool {
        lock.withLock { stored = nil }
        return true
    }
}

final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 1_000_000

    func advance(seconds: Int64) { lock.withLock { value += seconds * 1000 } }
    var clock: LockClock {
        LockClock(wallMilliseconds: { self.lock.withLock { self.value } }, monotonicMilliseconds: { self.lock.withLock { self.value } })
    }
}

@MainActor
@Suite("App model", .serialized)
struct AppModelTests {
    let password = "synthetic master password"
    let biometrics = MemoryBiometricVault()
    let clock = ManualClock()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wault-" + UUID().uuidString)

    func makeModel() async -> AppModel {
        let directory = directory
        let defaults = UserDefaults(suiteName: "wault-tests-" + UUID().uuidString)!
        let model = AppModel(directory: { directory }, biometrics: biometrics, defaults: defaults, clock: clock.clock)
        await model.open()
        return model
    }

    func unlockedModel() async -> AppModel {
        let model = await makeModel()
        await model.create(password)
        model.finishRecoveryKey()
        return model
    }

    func settle(_ model: AppModel) async {
        for _ in 0..<200 where model.stage != .locked { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(50))
    }

    @Test func onboardingShowsTheRecoveryKeyOnceAndThenTheVault() async throws {
        let model = await makeModel()
        #expect(model.stage == .onboarding)
        await model.create(password)
        guard case .recoveryKey(let key) = model.stage else {
            Issue.record("no recovery key")
            return
        }
        model.finishRecoveryKey()
        #expect(model.stage == .unlocked)
        model.lockNow()
        await settle(model)
        #expect(model.stage == .locked)
        await model.unlockWithRecoveryKey("AAAA")
        #expect(model.unlockMessage == .wrongRecoveryKey)
        await model.unlockWithRecoveryKey(key)
        #expect(model.stage == .unlocked)
    }

    @Test func recoveryUnlockAsksForANewMasterPassword() async throws {
        let model = await makeModel()
        await model.create(password)
        guard case .recoveryKey(let key) = model.stage else {
            Issue.record("no recovery key")
            return
        }
        model.finishRecoveryKey()
        #expect(!model.promptsPasswordReset)
        model.lockNow()
        await settle(model)
        await model.unlockWithRecoveryKey(key)
        #expect(model.promptsPasswordReset)
        #expect(await model.resetMasterPassword(password + " reset") == .changed)
        #expect(!model.settings.needsNewMasterPassword)
        model.lockNow()
        await settle(model)
        #expect(!model.promptsPasswordReset)
        await model.unlock(password)
        #expect(model.stage == .locked)
        await model.unlock(password + " reset")
        #expect(model.stage == .unlocked)
        #expect(!model.promptsPasswordReset)
    }

    @Test func theDuressPasswordEmptiesTheSyntheticVaultAndBiometrics() async throws {
        let duress = "synthetic duress password"
        let model = await unlockedModel()
        #expect(await model.enableBiometrics(password: password) == .enabled)
        #expect(await model.setDuressPassword(password) == .matchesMaster)
        #expect(await model.setDuressPassword(duress) == .changed)
        #expect(model.settings.hasDuressPassword)
        #expect(await model.changeMasterPassword(current: password, new: duress) == .matchesDuress)
        model.lockNow()
        await settle(model)
        await model.unlock(duress)
        #expect(model.stage == .onboarding)
        #expect(!biometrics.holdsSecret())
        #expect(model.snapshot.items.isEmpty)
    }

    @Test func backgroundLocksImmediatelyAndClearsTheSnapshot() async throws {
        let model = await unlockedModel()
        try #require(await model.perform { try await $0.createItem(.login(LoginContent(title: "a"))) } != nil)
        #expect(model.snapshot.items.count == 1)
        model.enterBackground()
        #expect(model.stage == .locked)
        #expect(model.snapshot.items.isEmpty)
        #expect(await model.perform { await $0.snapshot() } == nil)
        await model.unlock(password)
        #expect(model.stage == .locked)
        model.enterForeground()
        await model.unlock("synthetic wrong password")
        #expect(model.unlockMessage == .wrongPassword(remaining: 4))
        #expect(model.stage == .locked)
        await model.unlock(password)
        #expect(model.stage == .unlocked)
        #expect(model.snapshot.items.count == 1)
    }

    @Test func aTimeoutIsCheckedBeforeTheVaultIsShownAgain() async {
        let model = await unlockedModel()
        await model.perform { try await $0.setAutoLockSeconds(60) }
        model.enterBackground()
        #expect(model.stage == .unlocked)
        clock.advance(seconds: 59)
        model.enterForeground()
        #expect(model.stage == .unlocked)
        model.enterBackground()
        clock.advance(seconds: 60)
        model.enterForeground()
        #expect(model.stage == .locked)
        #expect(model.snapshot == VaultSnapshot())
    }

    @Test func leavingTheAppDuringAnUnlockKeepsItLocked() async {
        let model = await unlockedModel()
        model.lockNow()
        await settle(model)
        async let attempt: Void = model.unlock(password)
        while !model.busy { await Task.yield() }
        model.enterBackground()
        await attempt
        #expect(model.stage == .locked)
        #expect(model.snapshot == VaultSnapshot())
    }

    @Test func biometricsNeedTheRealPasswordAndFollowPasswordChanges() async {
        let model = await unlockedModel()
        #expect(await model.enableBiometrics(password: "synthetic wrong password") == .wrongPassword)
        #expect(!biometrics.holdsSecret())
        #expect(await model.enableBiometrics(password: password) == .enabled)
        #expect(model.settings.biometricUnlock)
        model.lockNow()
        await settle(model)
        await model.unlockWithBiometrics()
        #expect(model.stage == .unlocked)
        #expect(await model.changeMasterPassword(current: password, new: password + " 2") == .changed)
        #expect(!model.settings.biometricUnlock)
        #expect(!biometrics.holdsSecret())
    }

    @Test func aStaleBiometricSecretIsDiscarded() async throws {
        let model = await unlockedModel()
        #expect(await model.enableBiometrics(password: password) == .enabled)
        model.lockNow()
        await settle(model)
        var stale = Data("synthetic stale password".utf8)
        _ = await biometrics.enroll(SecretBytes(consuming: &stale), reason: "")
        await model.unlockWithBiometrics()
        #expect(model.stage == .locked)
        #expect(model.unlockMessage == .biometricInvalidated)
        #expect(!biometrics.holdsSecret())
    }

    @Test func aFreshInstallDropsAnOldBiometricSecret() async {
        var old = Data("synthetic old password".utf8)
        _ = await biometrics.enroll(SecretBytes(consuming: &old), reason: "")
        _ = await makeModel()
        #expect(!biometrics.holdsSecret())
    }

    @Test func wipingASyntheticVaultReturnsToOnboarding() async {
        let model = await unlockedModel()
        await model.perform { try await $0.createItem(.login(LoginContent(title: "a"))) }
        #expect(await model.wipe())
        #expect(model.stage == .onboarding)
        await model.create(password)
        model.finishRecoveryKey()
        #expect(model.stage == .unlocked)
        #expect(model.snapshot.items.isEmpty)
    }
}
