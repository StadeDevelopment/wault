import Foundation
import StadeCrypto
import StadeStorage
import Testing
@testable import WaultKit

@Suite("Recovery reset and duress", .serialized)
struct VaultPasswordTests {
    let master = "synthetic master password"
    let next = "synthetic second password"
    let duress = "synthetic duress password"

    func session(_ directory: URL) throws -> VaultSession {
        try VaultSession(directory: directory, parameters: fastParameters, deviceLabel: "Test")
    }

    func note(_ title: String) -> ItemContent { .note(NoteContent(title: title)) }

    @Test func aRecoveredVaultGetsANewMasterPassword() async throws {
        let directory = try temporaryDirectory()
        let session = try session(directory)
        let recovery = try await session.create(master).recoveryKey
        try await session.createItem(note("kept"))
        #expect(await !session.settings.needsNewMasterPassword)
        #expect(try await session.resetMasterPassword(next) == .unavailable)
        await session.lock()
        await #expect(throws: VaultFailure.locked) { try await session.resetMasterPassword(next) }

        #expect(try await session.unlockWithRecoveryKey(recovery) == .success)
        #expect(await session.settings.needsNewMasterPassword)
        await #expect(throws: VaultFailure.invalidPassword) { try await session.resetMasterPassword("short") }
        #expect(try await session.resetMasterPassword(next) == .changed)
        #expect(await !session.settings.needsNewMasterPassword)
        #expect(try await session.rotateDataKey())
        try await session.close()

        let reopened = try self.session(directory)
        guard case .wrong = try await reopened.unlock(master) else { Issue.record("the old password still works"); return }
        #expect(try await reopened.unlock(next) == .success)
        #expect(await reopened.snapshot().items.map(\.title) == ["kept"])
        await reopened.lock()
        #expect(try await reopened.unlockWithRecoveryKey(recovery) == .success)
        #expect(await reopened.snapshot().items.map(\.title) == ["kept"])
    }

    @Test func aKotlinVaultCanBeResetAfterRecovery() async throws {
        let golden = try GoldenVaults.load()
        let session = try session(Golden.copyVault("plain"))
        #expect(try await session.unlockWithRecoveryKey(golden.plain.recoveryKey) == .success)
        #expect(try await session.resetMasterPassword(next) == .changed)
        await session.lock()
        #expect(try await session.unlock(next) == .success)
        #expect(await session.snapshot().items.count == 7)
    }

    @Test func anUnfinishedKeyRotationRefusesRecoveryAndLosesNothing() async throws {
        let directory = try temporaryDirectory()
        let session = try session(directory)
        let recovery = try await session.create(master).recoveryKey
        try await session.createItem(note("old generation"))
        try await session.close()
        let vault = FileVault(
            directory: try ProtectedDirectory(url: directory), crypto: WaultCrypto(), parameters: fastParameters, now: { 0 }
        )
        #expect(try vault.unlock(master) == .success)
        #expect(try vault.beginRotation() != nil)
        vault.lock()

        let recovered = try self.session(directory)
        await #expect(throws: VaultFailure.unreadableMetadata) { try await recovered.unlockWithRecoveryKey(recovery) }
        #expect(await !recovered.isUnlocked)
        #expect(await !recovered.settings.needsNewMasterPassword)
        #expect(try await recovered.unlock(master) == .success)
        #expect(await recovered.snapshot().items.map(\.title) == ["old generation"])
        #expect(await recovered.snapshot().undecodableCount == 0)
    }

    @Test func theDuressPasswordDestroysOnlyItsOwnSyntheticVault() async throws {
        let directory = try temporaryDirectory()
        let other = try temporaryDirectory()
        let bystander = try session(other)
        _ = try await bystander.create(master)
        let session = try session(directory)
        let recovery = try await session.create(master).recoveryKey
        try await session.createItem(note("gone"))
        #expect(try await session.setDuressPassword(master) == .matchesMasterPassword)
        #expect(await !session.settings.hasDuressPassword)
        #expect(try await session.setDuressPassword(duress) == .saved)
        #expect(await session.settings.hasDuressPassword)
        #expect(try await session.matchesDuressPassword(duress))
        await #expect(throws: VaultFailure.invalidPassword) {
            try await session.changeMasterPassword(current: master, new: duress)
        }
        await session.lock()
        #expect(await !session.settings.hasDuressPassword)
        #expect(try await session.unlockWithRecoveryKey(recovery) == .success)
        #expect(try await session.resetMasterPassword(duress) == .matchesDuressPassword)
        await session.lock()
        #expect(try await session.unlock(master) == .success)
        await session.lock()

        #expect(try await session.unlock(duress) == .duress)
        #expect(try await session.unlock(master) == .failure(.closed))
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(left.isEmpty)
        #expect(try await self.session(directory).presence == .absent)
        await bystander.lock()
        #expect(try await bystander.unlock(master) == .success)
    }

    @Test func aRemovedDuressPasswordIsJustWrong() async throws {
        let session = try session(temporaryDirectory())
        _ = try await session.create(master)
        #expect(try await session.setDuressPassword(duress) == .saved)
        try await session.removeDuressPassword()
        await session.lock()
        guard case .wrong = try await session.unlock(duress) else { Issue.record("still active"); return }
        #expect(try await session.unlock(master) == .success)
    }

    @Test func aVaultWhoseTwoPasswordsAreEqualOpensAndKeepsItsRecords() async throws {
        let directory = try temporaryDirectory(), other = try temporaryDirectory()
        let session = try session(directory)
        _ = try await session.create(master)
        try await session.createItem(note("kept"))
        try await session.close()
        let donor = try self.session(other)
        _ = try await donor.create(next)
        #expect(try await donor.setDuressPassword(master) == .saved)
        try await donor.close()
        let file = directory.appendingPathComponent(FileVault.metaName)
        var meta = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let entry = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: other.appendingPathComponent(FileVault.metaName))) as? [String: Any]
        )
        for key in ["duressKdf", "duressVerifier"] { meta[key] = entry[key] }
        try JSONSerialization.data(withJSONObject: meta).write(to: file)

        let reopened = try self.session(directory)
        #expect(try await reopened.unlock(master) == .success)
        #expect(await reopened.snapshot().items.map(\.title) == ["kept"])
        #expect(await !reopened.settings.hasDuressPassword)
        #expect(await reopened.takeDuressRemovalNotice())
        #expect(await !reopened.takeDuressRemovalNotice())
        await reopened.lock()
        #expect(try await reopened.unlock(master) == .success)
        #expect(await !reopened.takeDuressRemovalNotice())
        #expect(try await reopened.setDuressPassword(duress) == .saved)
        await reopened.lock()
        #expect(try await reopened.unlock(duress) == .duress)
    }
}
