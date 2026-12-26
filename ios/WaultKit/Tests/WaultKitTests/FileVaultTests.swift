import Foundation
import StadeCrypto
import StadeStorage
import Testing
@testable import WaultKit

@Suite("Vault files", .serialized)
struct FileVaultTests {
    let golden: GoldenVaults
    let clock = TestClock()

    init() throws { golden = try GoldenVaults.load() }

    func vault(_ directory: URL, seed: String? = nil) throws -> FileVault {
        let clock = clock
        return FileVault(
            directory: try ProtectedDirectory(url: directory),
            crypto: seed.map(DeterministicRandom.crypto) ?? WaultCrypto(),
            parameters: fastParameters,
            now: { clock.now }
        )
    }

    func key(_ vault: FileVault) throws -> String {
        try vault.withDataKey { $0.hexadecimal }
    }

    @Test func setupWritesTheSameFileAsKotlin() throws {
        let directory = try temporaryDirectory()
        let vault = try vault(directory, seed: golden.setupOnly.seed)
        let outcome = try vault.setup(golden.master)
        #expect(outcome == SetupOutcome(vaultId: golden.setupOnly.vaultId, recoveryKey: golden.setupOnly.recoveryKey))
        #expect(try key(vault) == golden.setupOnly.dataKey)
        #expect(try String(contentsOf: directory.appendingPathComponent("wault.vault"), encoding: .utf8) == golden.setupOnly.file)
        #expect(throws: VaultFailure.alreadyInitialized) { try vault.setup(golden.master) }
    }

    @Test(arguments: ["plain", "rotated"])
    func opensAKotlinVaultWithPasswordAndRecoveryKey(_ name: String) throws {
        let state = name == "plain" ? golden.plain : golden.rotated
        let vault = try vault(Golden.copyVault(name))
        #expect(try vault.unlock(golden.master) == .success)
        #expect(try key(vault) == state.dataKey)
        #expect(vault.keyGeneration == state.generation)
        vault.lock()
        #expect(throws: VaultFailure.locked) { try key(vault) }
        #expect(try vault.unlockWithRecoveryKey(state.recoveryKey.lowercased().replacingOccurrences(of: "-", with: " ")) == .success)
        #expect(try key(vault) == state.dataKey)
        vault.lock()
        #expect(try vault.unlockWithRecoveryKey("AAAA-AAAA") == .wrong(remainingBeforeLockout: 0))
        #expect(!vault.isUnlocked)
    }

    @Test func opensAVaultWhosePasswordWasChangedInKotlin() throws {
        let vault = try vault(Golden.copyVault("changed"))
        #expect(try vault.unlock(golden.master) == .wrong(remainingBeforeLockout: 4))
        #expect(try vault.unlock(golden.changed) == .success)
        #expect(vault.hasDuressPassword)
        vault.lock()
        #expect(try vault.unlock(golden.duress) == .duress)
        #expect(!vault.isUnlocked)
    }

    @Test func wrongPasswordsLockOutOnTheProductSchedule() throws {
        let vault = try vault(Golden.copyVault("plain"))
        #expect(try vault.unlock("wrong") == .wrong(remainingBeforeLockout: 4))
        #expect(try vault.unlock("wrong") == .wrong(remainingBeforeLockout: 3))
        for seconds: Int64 in [5, 15, 30, 60, 300, 900, 3600, 86400, 86400] {
            let until = clock.now + seconds * 1000
            #expect(try vault.unlock("wrong") == .lockedOut(untilMillis: until))
            #expect(try vault.unlock(golden.master) == .lockedOut(untilMillis: until))
            clock.advance(seconds * 1000)
        }
        #expect(vault.failedAttempts == 11)
        #expect(try vault.unlock(golden.master) == .success)
        #expect(vault.failedAttempts == 0)
    }

    @Test func aLockoutSurvivesReopeningTheVault() throws {
        let directory = try Golden.copyVault("plain")
        let first = try vault(directory)
        for _ in 0..<3 { _ = try first.unlock("wrong") }
        guard case .lockedOut = try vault(directory).unlock(golden.master) else {
            Issue.record("the lockout was forgotten")
            return
        }
    }

    @Test func passwordChangeKeepsDataAndRecoveryKeys() throws {
        let directory = try Golden.copyVault("plain")
        let vault = try vault(directory)
        #expect(try vault.unlock(golden.master) == .success)
        #expect(try !vault.changeMasterPassword(current: "wrong", new: golden.changed))
        #expect(try vault.changeMasterPassword(current: golden.master, new: golden.changed))
        let reopened = try self.vault(directory)
        #expect(try reopened.unlock(golden.master) == .wrong(remainingBeforeLockout: 4))
        #expect(try reopened.unlock(golden.changed) == .success)
        #expect(try key(reopened) == golden.plain.dataKey)
        reopened.lock()
        #expect(try reopened.unlockWithRecoveryKey(golden.plain.recoveryKey) == .success)
        #expect(try key(reopened) == golden.plain.dataKey)
    }

    @Test func unreadableMetadataIsNeverTreatedAsAnEmptyVault() throws {
        let directory = try temporaryDirectory()
        try Data("{broken".utf8).write(to: directory.appendingPathComponent("wault.vault"))
        let vault = try vault(directory)
        #expect(vault.isInitialized)
        #expect(try vault.unlock(golden.master) == .failure(.unreadableMetadata))
        #expect(throws: VaultFailure.alreadyInitialized) { try vault.setup(golden.master) }
        #expect(try String(contentsOf: directory.appendingPathComponent("wault.vault"), encoding: .utf8) == "{broken")
    }

    @Test func aPendingPairingBlocksUnlock() throws {
        let directory = try Golden.copyVault("plain")
        try Data("staged".utf8).write(to: directory.appendingPathComponent("wault.pairing.pending"))
        #expect(try vault(directory).unlock(golden.master) == .failure(.pairingRecoveryRequired))
    }

    @Test func destroyingASyntheticVaultRemovesEveryKeyCopy() throws {
        let directory = try Golden.copyVault("plain")
        try Data("leftover".utf8).write(to: directory.appendingPathComponent(".wault-meta-old.tmp"))
        let vault = try vault(directory)
        #expect(try vault.unlock(golden.master) == .success)
        #expect(vault.destroyKeyMaterial() == KeyMaterialDestruction(inaccessible: true, removed: true))
        #expect(!vault.isUnlocked)
        #expect(!vault.keyMaterialRemains)
        #expect(try vault.unlock(golden.master) == .notInitialized)
    }
}
