import Foundation
import StadeCrypto
import StadeStorage
import Testing
@testable import WaultKit

@Suite("Vault session", .serialized)
struct VaultSessionTests {
    let password = "synthetic master password"
    let clock = TestClock()

    func session(_ directory: URL) throws -> VaultSession {
        let clock = clock
        return try VaultSession(directory: directory, parameters: fastParameters, deviceLabel: "Test", now: { clock.now })
    }

    func login(_ title: String, _ password: String) -> ItemContent {
        var content = LoginContent(title: title)
        content.password = password
        return .login(content)
    }

    @Test(arguments: ["plain", "rotated", "pending"])
    func readsEveryRecordOfAKotlinVault(_ name: String) async throws {
        let golden = try GoldenVaults.load()
        let directory = try Golden.copyVault(name)
        let session = try session(directory)
        #expect(await session.presence == .present)
        #expect(try await session.unlock(golden.master) == .success)
        let snapshot = await session.snapshot()
        #expect(snapshot.undecodableCount == 0)
        #expect(snapshot.items.count == 7)
        #expect(snapshot.folders.count == 1)
        if name != "pending" {
            let state = name == "plain" ? golden.plain : golden.rotated
            for expected in state.items {
                let item = try #require(snapshot.items.first { $0.id == expected.id })
                #expect(item.title == expected.title)
                #expect(item.type.rawValue.lowercased() == expected.type.lowercased())
                #expect(item.revision == expected.revision)
                #expect(item.createdAt == expected.createdAt)
                #expect(item.updatedAt == expected.updatedAt)
                #expect(item.folderId == expected.folderId)
                #expect(item.favorite == expected.favorite)
            }
            let created = try await session.createItem(login("iOS", "p"))
            #expect(created.updatedBy == state.deviceId)
        }
        try await session.close()
        let reopened = try self.session(directory)
        #expect(try await reopened.unlock(golden.master) == .success)
        #expect(await reopened.snapshot().undecodableCount == 0)
    }

    @Test func aRotationLeftHalfwayByKotlinIsFinished() async throws {
        let golden = try GoldenVaults.load()
        let directory = try Golden.copyVault("pending")
        let session = try session(directory)
        #expect(try await session.unlock(golden.master) == .success)
        try await session.close()
        let contents = try Data(contentsOf: directory.appendingPathComponent("wault.vault"))
        let meta = try JSONDecoder().decode(VaultMeta.self, from: contents)
        #expect(meta.generation == 1)
        #expect(meta.previousWrappedDek == nil)
        let database = try WaultDatabase(path: directory.appendingPathComponent("wault.db").path)
        let codec = ItemCodec(crypto: WaultCrypto())
        #expect(try database.records(.item, includingDeleted: true).allSatisfy { codec.generation(of: $0.payload) == 1 })
        #expect(try database.records(.folder, includingDeleted: false).allSatisfy { codec.generation(of: $0.payload) == 1 })
    }

    @Test func createsPersistsAndReopens() async throws {
        let directory = try temporaryDirectory()
        let first = try session(directory)
        #expect(await first.presence == .absent)
        await #expect(throws: VaultFailure.invalidPassword) { try await first.create("short") }
        let setup = try await first.create(password)
        #expect(setup.recoveryKey.count == 39)
        let folder = try #require(try await first.apply(.create(name: " İş ", icon: "work")))
        #expect(folder.name == "İş")
        let item = try await first.createItem(login("GitHub", "one"), folderId: folder.id)
        try await first.close()

        let second = try session(directory)
        #expect(await second.presence == .present)
        #expect(await second.snapshot().items.isEmpty)
        #expect(try await second.unlock("synthetic wrong password") == .wrong(remainingBeforeLockout: 4))
        #expect(await second.snapshot().items.isEmpty)
        #expect(try await second.unlock(password) == .success)
        #expect(await second.snapshot().items == [item])
        #expect(await second.snapshot().folders == [folder])
        await second.lock()
        #expect(await second.snapshot() == VaultSnapshot())
        #expect(try await second.unlockWithRecoveryKey(setup.recoveryKey) == .success)
        #expect(await second.snapshot().items == [item])
    }

    @Test func updatesKeepHistoryAndDeletesLeaveATombstone() async throws {
        let directory = try temporaryDirectory()
        let session = try session(directory)
        _ = try await session.create(password)
        let item = try await session.createItem(login("Bank", "one"))
        clock.advance(1000)
        let changed = try #require(try await session.updateItem(item.id, content: login("Bank", "two"), folderId: nil))
        guard case .login(let content) = changed.content else {
            Issue.record("wrong content")
            return
        }
        #expect(content.passwordHistory == [PasswordHistoryEntry(password: "one", replacedAt: clock.now)])
        #expect(content.passwordChangedAt == clock.now)
        #expect(changed.revision == 2)
        #expect(changed.createdAt == item.createdAt)
        try await session.setFavorite(item.id, true)
        #expect(await session.snapshot().items.first?.favorite == true)
        try await session.deleteItem(item.id)
        #expect(await session.snapshot().items.isEmpty)
        try await session.close()

        let database = try WaultDatabase(path: directory.appendingPathComponent("wault.db").path)
        #expect(try database.records(.item, includingDeleted: false).isEmpty)
        let rows = try database.records(.item, includingDeleted: true)
        #expect(rows.count == 1)
        #expect(rows[0].deleted)
        #expect(rows[0].revision == 4)
    }

    @Test func lockedSessionsRefuseWrites() async throws {
        let session = try session(try temporaryDirectory())
        _ = try await session.create(password)
        await session.lock()
        await #expect(throws: VaultFailure.locked) { try await session.createItem(login("x", "y")) }
        await #expect(throws: VaultFailure.locked) { try await session.setAutoLockSeconds(60) }
        await #expect(throws: VaultFailure.locked) { try await session.changeMasterPassword(current: password, new: password) }
    }

    @Test func nothingSecretReachesTheDiskInTheClear() async throws {
        let directory = try temporaryDirectory()
        let session = try session(directory)
        _ = try await session.create(password)
        _ = try await session.createItem(login("PLAINTEXTTITLE", "PLAINTEXTPASSWORD"))
        try await session.apply(.create(name: "PLAINTEXTFOLDER", icon: ""))
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.contains { $0.lastPathComponent == "wault.db" })
        for file in files {
            let contents = try Data(contentsOf: file)
            #expect(contents.range(of: Data("PLAINTEXT".utf8)) == nil)
            #expect(contents.range(of: Data(password.utf8)) == nil)
        }
    }

    @Test func rotationReencryptsEverythingAndKeepsTheRecoveryKey() async throws {
        let directory = try temporaryDirectory()
        let session = try session(directory)
        let setup = try await session.create(password)
        let item = try await session.createItem(login("a", "b"))
        #expect(try await session.rotateDataKey())
        #expect(await session.snapshot().items == [item])
        await session.lock()
        #expect(try await session.unlockWithRecoveryKey(setup.recoveryKey) == .success)
        #expect(await session.snapshot().items == [item])
    }

    @Test func settingsPersist() async throws {
        let directory = try temporaryDirectory()
        let session = try session(directory)
        _ = try await session.create(password)
        #expect(await session.settings == VaultSettings())
        try await session.setAutoLockSeconds(300)
        try await session.setClearsClipboard(false)
        try await session.setBiometricUnlock(true)
        try await session.close()
        let settings = await (try self.session(directory)).settings
        #expect(settings == VaultSettings(autoLockSeconds: 300, clearsClipboard: false, biometricUnlock: true))
    }

    private func opens(_ directory: URL, _ recoveryKey: String) async throws -> Bool {
        let reader = try session(directory)
        let outcome = try await reader.unlockWithRecoveryKey(recoveryKey)
        try await reader.close()
        return outcome == .success
    }

    @Test func anUnseenRecoveryKeyIsReplacedByOneThatOpensTheVault() async throws {
        let directory = try temporaryDirectory()
        let session = try session(directory)
        let dropped = try await session.create(password).recoveryKey
        let key = try #require(try await session.pendingRecoveryKey())
        #expect(key != dropped)
        #expect(try await opens(directory, key))
        #expect(try await !opens(directory, dropped))
        try await session.recoveryKeyShown()
        #expect(try await session.pendingRecoveryKey() == nil)
        #expect(try await opens(directory, key))
        await session.lock()
        #expect(try await session.unlock(password) == .success)
        #expect(try await session.pendingRecoveryKey() == nil)
    }

    @Test func anInterruptedSetupOffersTheRecoveryKeyAtTheNextUnlock() async throws {
        let directory = try temporaryDirectory()
        let first = try session(directory)
        _ = try await first.create(password)
        try await first.setDuressPassword(password + " duress")
        try await first.setAutoLockSeconds(300)
        try await first.close()
        let second = try session(directory)
        await #expect(throws: VaultFailure.locked) { try await second.pendingRecoveryKey() }
        #expect(try await second.unlock(password) == .success)
        let unseen = try #require(try await second.pendingRecoveryKey())
        try await second.close()
        let third = try session(directory)
        #expect(try await third.unlock(password) == .success)
        let key = try #require(try await third.pendingRecoveryKey())
        #expect(try await !opens(directory, unseen))
        #expect(try await opens(directory, key))
        #expect(try await third.changeMasterPassword(current: password, new: password + " changed"))
        #expect(try await opens(directory, key))
        #expect(await third.settings.hasDuressPassword)
        #expect(await third.settings.autoLockSeconds == 300)
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let contents = try Data(contentsOf: file)
            for secret in [unseen, key] {
                #expect(contents.range(of: Data(secret.utf8)) == nil, "\(file.lastPathComponent)")
                #expect(contents.range(of: Data(secret.filter { $0 != "-" }.utf8)) == nil, "\(file.lastPathComponent)")
            }
        }
    }

    @Test func openingWithTheRecoveryKeyProvesThatItIsKnown() async throws {
        let directory = try temporaryDirectory()
        let session = try session(directory)
        let key = try await session.create(password).recoveryKey
        await session.lock()
        #expect(try await session.unlockWithRecoveryKey(key) == .success)
        #expect(try await session.pendingRecoveryKey() == nil)
        #expect(try await session.resetMasterPassword(password + " reset") == .changed)
        #expect(try await session.pendingRecoveryKey() == nil)
        #expect(try await opens(directory, key))
    }

    @Test func syncSwitchesDefaultToOnAndPersist() async throws {
        let directory = try temporaryDirectory()
        let session = try session(directory)
        await #expect(throws: VaultFailure.locked) { try await session.setSyncsDevices(false) }
        await #expect(throws: VaultFailure.locked) { try await session.setUsesLocalNetwork(false) }
        _ = try await session.create(password)
        #expect(await session.settings.syncsDevices)
        #expect(await session.settings.usesLocalNetwork)
        try await session.setSyncsDevices(false)
        try await session.setUsesLocalNetwork(false)
        try await session.close()
        let reopened = try self.session(directory)
        #expect(try await reopened.unlock(password) == .success)
        #expect(await !reopened.settings.syncsDevices)
        #expect(await !reopened.settings.usesLocalNetwork)
        try await reopened.setSyncsDevices(true)
        #expect(await reopened.settings.syncsDevices)
        #expect(await !reopened.settings.usesLocalNetwork)
    }

    @Test func movingAnItemChangesOnlyItsFolder() async throws {
        let session = try session(try temporaryDirectory())
        _ = try await session.create(password)
        let folder = try #require(try await session.apply(.create(name: "Work", icon: "work")))
        let item = try await session.createItem(login("a", "b"), favorite: true)
        try await session.moveItem(item.id, toFolder: folder.id)
        var moved = try #require(await session.snapshot().items.first)
        #expect(moved.folderId == folder.id)
        #expect(moved.content == item.content)
        #expect(moved.favorite)
        #expect(moved.revision == item.revision + 1)
        try await session.moveItem(item.id, toFolder: nil)
        moved = try #require(await session.snapshot().items.first)
        #expect(moved.folderId == nil)
        await session.lock()
        await #expect(throws: VaultFailure.locked) { try await session.moveItem(item.id, toFolder: folder.id) }
    }

    @Test func recordsWithoutAKeyFileAreReportedNotReplaced() async throws {
        let directory = try temporaryDirectory()
        let session = try session(directory)
        _ = try await session.create(password)
        try await session.createItem(login("a", "b"))
        try await session.close()
        try FileManager.default.removeItem(at: directory.appendingPathComponent("wault.vault"))
        let reopened = try self.session(directory)
        #expect(await reopened.presence == .unreadable)
        await #expect(throws: VaultFailure.alreadyInitialized) { try await reopened.create(password) }
    }

    @Test func wipingASyntheticVaultLeavesNothingToOpen() async throws {
        let directory = try temporaryDirectory()
        let session = try session(directory)
        _ = try await session.create(password)
        try await session.createItem(login("a", "b"))
        #expect(await session.wipe().succeeded)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        await #expect(throws: VaultFailure.closed) { try await session.create(password) }
        let fresh = try self.session(directory)
        #expect(await fresh.presence == .absent)
        _ = try await fresh.create(password)
    }

    @Test func aFailedImportAddsNothing() async throws {
        let session = try session(try temporaryDirectory())
        _ = try await session.create(password)
        let codes = try #require(TotpImport.preview("otpauth://totp/a?secret=ABCD\notpauth://totp/b?secret=ABCD")).codes
        #expect(try await session.importCodes(codes) == 2)
        #expect(await session.snapshot().items.count == 2)
        await session.lock()
        await #expect(throws: VaultFailure.locked) { try await session.importCodes(codes) }
    }
}
