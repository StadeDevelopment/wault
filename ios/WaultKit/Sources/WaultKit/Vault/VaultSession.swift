import Foundation
import StadeCrypto
import StadeStorage

public struct VaultSnapshot: Equatable, Sendable {
    public var items: [VaultItem] = []
    public var folders: [Folder] = []
    public var undecodableCount = 0

    public init() {}
}

public struct VaultSettings: Equatable, Sendable {
    public var autoLockSeconds: Int
    public var clearsClipboard: Bool
    public var biometricUnlock: Bool
    public var hasDuressPassword = false
    public var needsNewMasterPassword = false
    public var syncsDevices = true
    public var usesLocalNetwork = true

    public init(autoLockSeconds: Int = 0, clearsClipboard: Bool = true, biometricUnlock: Bool = false) {
        self.autoLockSeconds = autoLockSeconds
        self.clearsClipboard = clearsClipboard
        self.biometricUnlock = biometricUnlock
    }
}

public enum VaultPresence: Equatable, Sendable {
    case absent
    case present
    case unreadable
}

public struct WipeReport: Equatable, Sendable {
    public let keyMaterial: KeyMaterialDestruction
    public let databaseRemoved: Bool

    public var succeeded: Bool { keyMaterial.inaccessible && keyMaterial.removed && databaseRemoved }
}

public enum FolderChange: Sendable {
    case create(name: String, icon: String)
    case update(id: String, name: String, icon: String)
    case delete(id: String)
}

public actor VaultSession {
    public static let autoLockOptions = [0, 30, 60, 300, 900, 3600, -1]
    private static let biometricKey = "security.biometricEnabled"
    private static let recoveryKeyPendingKey = "security.recoveryKeyPending"
    private static let syncKey = "security.syncEnabled"

    let vault: FileVault
    let database: WaultDatabase
    let device: LocalDeviceStore
    let items: ItemManager
    let folders: FolderManager
    let rotation: VaultRotation
    let now: @Sendable () -> Int64
    let codec: ItemCodec
    let crypto: WaultCrypto
    let peers: PeerStore
    var turns: [String: ExchangeTurn] = [:]
    private var closed = false

    public init(
        directory: URL,
        parameters: Argon2Parameters = KdfProfile.balanced,
        crypto: WaultCrypto = WaultCrypto(),
        deviceLabel: String,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) throws {
        let vault = FileVault(directory: try ProtectedDirectory(url: directory), crypto: crypto, parameters: parameters, now: now)
        let database = try WaultDatabase(path: vault.databaseFile.path)
        let committed = try database.value(PeerStore.commitKey)
        try vault.recoverPairing(committed: committed)
        if committed != nil { try database.removeValue(PeerStore.commitKey) }
        let codec = ItemCodec(crypto: crypto)
        let device = LocalDeviceStore(database: database, vault: vault, crypto: crypto, platform: "ios", defaultLabel: deviceLabel)
        self.vault = vault
        self.database = database
        self.device = device
        self.now = now
        self.codec = codec
        self.crypto = crypto
        peers = PeerStore(database: database, vault: vault, crypto: crypto, device: device, now: now)
        items = ItemManager(
            database: database, vault: vault, codec: codec, crypto: crypto,
            deviceId: { try device.device().id }, now: now
        )
        folders = FolderManager(
            database: database, vault: vault, codec: codec, crypto: crypto,
            deviceId: { try device.device().id }, now: now
        )
        rotation = VaultRotation(database: database, vault: vault, codec: codec, secretBox: SecretBox(crypto: crypto))
    }

    public static func vaultExists(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(FileVault.metaName).path)
    }

    public var presence: VaultPresence {
        if vault.isInitialized { return .present }
        if vault.keyMaterialRemains { return .unreadable }
        guard let rows = try? database.records(.item, includingDeleted: true) else { return .unreadable }
        return rows.isEmpty ? .absent : .unreadable
    }

    public var isUnlocked: Bool { !closed && vault.isUnlocked }

    public var lockoutUntilMillis: Int64 { vault.lockoutUntilMillis }

    public var settings: VaultSettings {
        let biometric = try? database.value(Self.biometricKey)
        var settings = VaultSettings(
            autoLockSeconds: vault.autoLockSeconds,
            clearsClipboard: vault.isClipboardClearEnabled,
            biometricUnlock: biometric == Data("1".utf8)
        )
        guard isUnlocked else { return settings }
        settings.hasDuressPassword = vault.hasDuressPassword
        settings.needsNewMasterPassword = vault.canResetMasterPassword
        settings.syncsDevices = (try? database.value(Self.syncKey)).map { $0 == Data("1".utf8) } ?? true
        settings.usesLocalNetwork = (try? database.isTransportEnabled(.lan)) ?? true
        return settings
    }

    public func create(_ masterPassword: String) throws -> SetupOutcome {
        guard !closed else { throw VaultFailure.closed }
        guard presence == .absent else { throw VaultFailure.alreadyInitialized }
        guard StrengthMeter.isAcceptableMasterPassword(masterPassword) else { throw VaultFailure.invalidPassword }
        try database.setValue(Data("1".utf8), for: Self.recoveryKeyPendingKey)
        let outcome = try vault.setup(masterPassword)
        try load()
        return outcome
    }

    public func unlock(_ masterPassword: String) throws -> UnlockOutcome {
        guard !closed else { return .failure(.closed) }
        let outcome = try vault.unlock(masterPassword)
        if outcome == .success { try load() }
        if outcome == .duress { _ = wipe() }
        return outcome
    }

    public func unlockWithRecoveryKey(_ recoveryKey: String) throws -> UnlockOutcome {
        guard !closed else { return .failure(.closed) }
        let outcome = try vault.unlockWithRecoveryKey(recoveryKey)
        if outcome == .success { try load() }
        return outcome
    }

    public func pendingRecoveryKey() throws -> String? {
        guard isUnlocked else { throw VaultFailure.locked }
        guard try database.value(Self.recoveryKeyPendingKey) == Data("1".utf8) else { return nil }
        if let recoveryKey = try vault.issueRecoveryKey() { return recoveryKey }
        try recoveryKeyShown()
        return nil
    }

    public func recoveryKeyShown() throws {
        guard !closed else { throw VaultFailure.closed }
        try database.setValue(Data("0".utf8), for: Self.recoveryKeyPendingKey)
    }

    public func verify(_ masterPassword: String) throws -> UnlockOutcome {
        guard isUnlocked else { throw VaultFailure.locked }
        let outcome = try vault.unlock(masterPassword)
        if outcome == .duress { _ = wipe() }
        return outcome
    }

    public func lock() {
        vault.lock()
        items.clear()
        folders.clear()
        device.forget()
    }

    public func snapshot() -> VaultSnapshot {
        var snapshot = VaultSnapshot()
        guard isUnlocked else { return snapshot }
        snapshot.items = items.items
        snapshot.folders = folders.folders
        snapshot.undecodableCount = items.undecodable.count
        return snapshot
    }

    public func resetMasterPassword(_ new: String) throws -> PasswordReset {
        guard isUnlocked else { throw VaultFailure.locked }
        guard StrengthMeter.isAcceptableMasterPassword(new) else { throw VaultFailure.invalidPassword }
        return try vault.resetMasterPassword(new)
    }

    public func setDuressPassword(_ password: String) throws -> DuressChange {
        guard isUnlocked else { throw VaultFailure.locked }
        guard StrengthMeter.isAcceptableMasterPassword(password) else { throw VaultFailure.invalidPassword }
        return try vault.setDuressPassword(password)
    }

    public func takeDuressRemovalNotice() -> Bool { vault.takeDuressRemovalNotice() }

    public func removeDuressPassword() throws {
        guard isUnlocked else { throw VaultFailure.locked }
        try vault.clearDuressPassword()
    }

    public func matchesDuressPassword(_ candidate: String) throws -> Bool {
        guard isUnlocked else { throw VaultFailure.locked }
        return vault.isDuressPassword(candidate)
    }

    public func changeMasterPassword(current: String, new: String) throws -> Bool {
        guard isUnlocked else { throw VaultFailure.locked }
        guard StrengthMeter.isAcceptableMasterPassword(new) else { throw VaultFailure.invalidPassword }
        return try vault.changeMasterPassword(current: current, new: new)
    }

    @discardableResult
    public func createItem(_ content: ItemContent, folderId: String? = nil, favorite: Bool = false) throws -> VaultItem {
        try items.create(content, folderId: folderId, favorite: favorite)
    }

    @discardableResult
    public func updateItem(_ id: String, content: ItemContent, folderId: String?) throws -> VaultItem? {
        try items.replaceContent(id, with: content, folderId: folderId)
    }

    public func setFavorite(_ id: String, _ favorite: Bool) throws {
        try items.update(id) { $0.favorite = favorite }
    }

    public func moveItem(_ id: String, toFolder folderId: String?) throws {
        guard isUnlocked else { throw VaultFailure.locked }
        try items.update(id) { $0.folderId = folderId }
    }

    public func deleteItem(_ id: String) throws {
        try items.delete(id)
    }

    public func importCodes(_ codes: [ImportedCode]) throws -> Int {
        try items.createAll(codes.map { ItemBody(content: $0.content) })
    }

    public func importRecords(_ preview: VaultImportPreview) throws -> Int {
        guard isUnlocked else { throw VaultFailure.locked }
        do {
            return try database.transaction {
                var identifiers = Dictionary(folders.folders.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
                for name in preview.folderNames where identifiers[name.lowercased()] == nil {
                    identifiers[name.lowercased()] = try folders.create(name: name, icon: "folder").id
                }
                return try items.createAll(preview.records.map { record in
                    ItemBody(
                        content: record.content,
                        folderId: record.folderName.flatMap { identifiers[$0.lowercased()] },
                        favorite: record.favorite
                    )
                })
            }
        } catch {
            try folders.load()
            throw error
        }
    }

    @discardableResult
    public func apply(_ change: FolderChange) throws -> Folder? {
        switch change {
        case .create(let name, let icon): return try folders.create(name: name, icon: icon)
        case .update(let id, let name, let icon): return try folders.update(id, name: name, icon: icon)
        case .delete(let id):
            try folders.delete(id)
            return nil
        }
    }

    public func setAutoLockSeconds(_ seconds: Int) throws {
        guard isUnlocked else { throw VaultFailure.locked }
        try vault.setAutoLockSeconds(seconds)
    }

    public func setClearsClipboard(_ enabled: Bool) throws {
        guard isUnlocked else { throw VaultFailure.locked }
        try vault.setClipboardClearEnabled(enabled)
    }

    public func setBiometricUnlock(_ enabled: Bool) throws {
        guard !closed else { throw VaultFailure.closed }
        try database.setValue(Data((enabled ? "1" : "0").utf8), for: Self.biometricKey)
    }

    public func setSyncsDevices(_ enabled: Bool) throws {
        guard isUnlocked else { throw VaultFailure.locked }
        try database.setValue(Data((enabled ? "1" : "0").utf8), for: Self.syncKey)
    }

    public func setUsesLocalNetwork(_ enabled: Bool) throws {
        guard isUnlocked else { throw VaultFailure.locked }
        try database.setTransport(.lan, enabled: enabled)
    }

    public func rotateDataKey() throws -> Bool {
        guard isUnlocked else { throw VaultFailure.locked }
        let report = try rotation.rotate()
        try items.load()
        try folders.load()
        return report?.succeeded ?? false
    }

    public func wipe() -> WipeReport {
        closed = true
        lock()
        let keyMaterial = vault.destroyKeyMaterial()
        try? database.clear()
        try? database.close()
        return WipeReport(keyMaterial: keyMaterial, databaseRemoved: vault.removeDatabaseFiles())
    }

    public func close() throws {
        guard !closed else { return }
        lock()
        closed = true
        try database.close()
    }

    private func load() throws {
        do {
            _ = try rotation.resumeIfPending()
            _ = try device.device()
            try folders.load()
            try items.load()
        } catch {
            lock()
            throw error
        }
    }
}
