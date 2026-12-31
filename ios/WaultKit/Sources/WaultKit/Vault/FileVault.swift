import Foundation
import StadeCrypto
import StadeSecurity
import StadeStorage

public enum KdfProfile {
    public static let interactive = Argon2Parameters(memoryKib: 19 * 1024, iterations: 2, parallelism: 1)
    public static let balanced = Argon2Parameters(memoryKib: 64 * 1024, iterations: 3, parallelism: 4)
    public static let hardened = Argon2Parameters(memoryKib: 256 * 1024, iterations: 4, parallelism: 4)
}

public enum VaultFailure: Error, Equatable, Sendable {
    case locked
    case notInitialized
    case alreadyInitialized
    case invalidPassword
    case unreadableMetadata
    case pairingRecoveryRequired
    case closed
}

public enum UnlockOutcome: Equatable, Sendable {
    case success
    case notInitialized
    case wrong(remainingBeforeLockout: Int)
    case lockedOut(untilMillis: Int64)
    case duress
    case failure(VaultFailure)
}

public enum PasswordReset: Equatable, Sendable {
    case changed
    case unavailable
    case matchesDuressPassword
}

public enum DuressChange: Equatable, Sendable {
    case saved
    case matchesMasterPassword
}

public struct SetupOutcome: Equatable, Sendable {
    public let vaultId: String
    public let recoveryKey: String
}

struct RotationHandle: Equatable {
    let previousGeneration: Int
    let newGeneration: Int
}

public struct KeyMaterialDestruction: Equatable, Sendable {
    public let inaccessible: Bool
    public let removed: Bool
}

final class FileVault {
    static let metaName = "wault.vault"
    static let databaseName = "wault.db"
    private static let stagedPairingName = "wault.pairing.pending"
    private static let copyPrefix = ".wault-meta-"
    private static let copySuffix = ".tmp"
    private static let verifierPlaintext = Data("WAULT-VERIFY-01".utf8)
    private static let duressPlaintext = Data("WAULT-DURESS-01".utf8)
    private static let recoveryInfo = Data("wault.recovery.v1".utf8)
    private static let lockoutThreshold = 5
    private static let keyLength = 32
    private static let saltLength = 16
    private static let recoveryLength = 20

    private let directory: ProtectedDirectory
    private let crypto: WaultCrypto
    private let parameters: Argon2Parameters
    private let now: @Sendable () -> Int64

    private var dataKey: SecretBytes?
    private var previousDataKey: SecretBytes?
    private var wrappingKey: SecretBytes?
    private var recoveryKey: SecretBytes?
    private var cached: VaultMeta?

    init(
        directory: ProtectedDirectory,
        crypto: WaultCrypto,
        parameters: Argon2Parameters,
        now: @escaping @Sendable () -> Int64
    ) {
        self.directory = directory
        self.crypto = crypto
        self.parameters = parameters
        self.now = now
    }

    private var metaFile: URL { directory.file(Self.metaName) }
    private var stagedPairing: URL { directory.file(Self.stagedPairingName) }
    var databaseFile: URL { directory.file(Self.databaseName) }

    var isInitialized: Bool {
        guard exists(metaFile),
              let size = try? FileManager.default.attributesOfItem(atPath: metaFile.path)[.size] as? Int, size > 0
        else { return false }
        return !DurableFile.containsOnlyZeros(metaFile)
    }

    var isUnlocked: Bool { dataKey != nil }

    var canResetMasterPassword: Bool {
        dataKey != nil && recoveryKey != nil && currentMeta?.previousWrappedDek == nil
    }

    var vaultId: String? { currentMeta?.vaultId }
    var keyGeneration: Int { currentMeta?.generation ?? 0 }
    var autoLockSeconds: Int { currentMeta?.policy.autoLockSeconds ?? 0 }
    var isClipboardClearEnabled: Bool { currentMeta?.policy.clipboardClear ?? true }
    var isScreenshotBlockingEnabled: Bool { currentMeta?.policy.screenshotBlocking ?? true }
    var failedAttempts: Int { currentMeta?.state.failedAttempts ?? 0 }
    var lockoutUntilMillis: Int64 { currentMeta?.state.lockoutUntilMillis ?? 0 }
    private(set) var removedDuressPassword = false
    var hasDuressPassword: Bool { currentMeta?.duressVerifier != nil }

    var pendingRotation: RotationHandle? {
        guard let meta = currentMeta, meta.previousWrappedDek != nil, let previous = meta.previousGeneration else { return nil }
        return RotationHandle(previousGeneration: previous, newGeneration: meta.generation)
    }

    func setup(_ masterPassword: String) throws -> SetupOutcome {
        guard !masterPassword.isEmpty else { throw VaultFailure.invalidPassword }
        guard !isInitialized else { throw VaultFailure.alreadyInitialized }
        let vaultId = try crypto.randomIdentifier()
        var newKey = try crypto.randomBytes(Self.keyLength)
        var recoveryBytes = try crypto.randomBytes(Self.recoveryLength)
        defer {
            newKey.erase()
            recoveryBytes.erase()
        }
        let recoveryKey = Self.formatRecoveryKey(recoveryBytes)
        let salt = try crypto.randomBytes(Self.saltLength)
        let derived = try derive(masterPassword, salt: salt, parameters: parameters)
        let recoverySalt = try crypto.randomBytes(Self.saltLength)
        var recoveryKek = try crypto.hkdf(recoveryBytes, salt: recoverySalt, info: Self.recoveryInfo, length: Self.keyLength)
        defer { recoveryKek.erase() }

        let meta = try derived.withData { kek in
            var meta = VaultMeta(
                vaultId: vaultId,
                kdf: configuration(salt),
                verifier: try seal(kek, Self.verifierPlaintext),
                wrappedDek: try seal(kek, newKey)
            )
            meta.recovery = try seal(recoveryKek, newKey)
            meta.recoverySalt = recoverySalt.hexadecimal
            meta.recoveryKekWrapped = try seal(kek, recoveryKek)
            return meta
        }
        try writeMeta(meta)
        install(dataKey: SecretBytes(copying: newKey), previous: nil, wrappingKey: derived)
        return SetupOutcome(vaultId: vaultId, recoveryKey: recoveryKey)
    }

    func unlock(_ masterPassword: String) throws -> UnlockOutcome {
        if exists(stagedPairing) { return .failure(.pairingRecoveryRequired) }
        guard exists(metaFile) else { return .notInitialized }
        guard var meta = readMeta() else { return .failure(.unreadableMetadata) }
        if meta.state.lockoutUntilMillis > now() { return .lockedOut(untilMillis: meta.state.lockoutUntilMillis) }
        let matchesDuress = isDuressPassword(masterPassword)

        guard let salt = Data(hexadecimal: meta.kdf.salt) else { return .failure(.unreadableMetadata) }
        let derived = try derive(masterPassword, salt: salt, parameters: meta.kdf.parameters)
        guard try verifies(derived, meta.verifier, Self.verifierPlaintext) else {
            if matchesDuress { return .duress }
            meta.state.failedAttempts += 1
            meta.state.lockoutUntilMillis = lockout(after: meta.state.failedAttempts)
            try writeMeta(meta)
            if meta.state.lockoutUntilMillis > now() { return .lockedOut(untilMillis: meta.state.lockoutUntilMillis) }
            return .wrong(remainingBeforeLockout: max(Self.lockoutThreshold - meta.state.failedAttempts, 0))
        }
        guard let unwrapped = try openSecret(derived, meta.wrappedDek) else { return .failure(.unreadableMetadata) }
        let previous = try meta.previousWrappedDek.flatMap { try openSecret(derived, $0) }
        meta.state = LockState()
        if matchesDuress {
            meta.duressKdf = nil
            meta.duressVerifier = nil
        }
        try writeMeta(meta)
        removedDuressPassword = removedDuressPassword || matchesDuress
        install(dataKey: unwrapped, previous: previous, wrappingKey: derived)
        return .success
    }

    func unlockWithRecoveryKey(_ recoveryKey: String) throws -> UnlockOutcome {
        if exists(stagedPairing) { return .failure(.pairingRecoveryRequired) }
        guard exists(metaFile) else { return .notInitialized }
        guard var meta = readMeta(), let blob = meta.recovery, let salt = meta.recoverySalt.flatMap({ Data(hexadecimal: $0) })
        else { return .failure(.unreadableMetadata) }
        let normalized = recoveryKey.uppercased().utf16.filter { KotlinText.isLetter($0) || KotlinText.isDigit($0) }
        guard var bytes = Base32.decode(String(decoding: normalized, as: UTF16.self)) else { return .wrong(remainingBeforeLockout: 0) }
        defer { bytes.erase() }
        var recoveryKek = try crypto.hkdf(bytes, salt: salt, info: Self.recoveryInfo, length: Self.keyLength)
        defer { recoveryKek.erase() }
        guard var unwrapped = open(recoveryKek, blob) else { return .wrong(remainingBeforeLockout: 0) }
        meta.state = LockState()
        try writeMeta(meta)
        install(dataKey: SecretBytes(consuming: &unwrapped), previous: nil, wrappingKey: nil)
        self.recoveryKey = SecretBytes(copying: recoveryKek)
        return .success
    }

    func lock() {
        dataKey?.erase()
        previousDataKey?.erase()
        wrappingKey?.erase()
        recoveryKey?.erase()
        dataKey = nil
        previousDataKey = nil
        wrappingKey = nil
        recoveryKey = nil
    }

    func changeMasterPassword(current: String, new: String) throws -> Bool {
        guard !new.isEmpty, !isDuressPassword(new) else { throw VaultFailure.invalidPassword }
        guard var meta = readMeta(), let salt = Data(hexadecimal: meta.kdf.salt) else { return false }
        let currentKek = try derive(current, salt: salt, parameters: meta.kdf.parameters)
        guard try verifies(currentKek, meta.verifier, Self.verifierPlaintext),
              let currentKey = try openSecret(currentKek, meta.wrappedDek)
        else { return false }
        let previous = try meta.previousWrappedDek.flatMap { try openSecret(currentKek, $0) }
        let recoveryKek = try meta.recoveryKekWrapped.flatMap { try openSecret(currentKek, $0) }

        let newSalt = try crypto.randomBytes(Self.saltLength)
        let newKek = try derive(new, salt: newSalt, parameters: parameters)
        meta.kdf = configuration(newSalt)
        try newKek.withData { kek in
            meta.verifier = try seal(kek, Self.verifierPlaintext)
            meta.wrappedDek = try currentKey.withData { try seal(kek, $0) }
            meta.previousWrappedDek = try previous?.withData { try seal(kek, $0) }
            meta.recoveryKekWrapped = try recoveryKek?.withData { try seal(kek, $0) }
        }
        meta.state = LockState()
        try writeMeta(meta)
        install(dataKey: currentKey, previous: previous, wrappingKey: newKek)
        return true
    }

    func resetMasterPassword(_ new: String) throws -> PasswordReset {
        guard !new.isEmpty else { throw VaultFailure.invalidPassword }
        guard canResetMasterPassword, let dataKey, let recoveryKey, var meta = readMeta() else { return .unavailable }
        guard !isDuressPassword(new) else { return .matchesDuressPassword }
        let salt = try crypto.randomBytes(Self.saltLength)
        let kek = try derive(new, salt: salt, parameters: parameters)
        meta.kdf = configuration(salt)
        try kek.withData { key in
            meta.verifier = try seal(key, Self.verifierPlaintext)
            meta.wrappedDek = try dataKey.withData { try seal(key, $0) }
            meta.recoveryKekWrapped = try recoveryKey.withData { try seal(key, $0) }
        }
        meta.state = LockState()
        try writeMeta(meta)
        recoveryKey.erase()
        self.recoveryKey = nil
        wrappingKey = kek
        return .changed
    }

    func isMasterPassword(_ candidate: String) throws -> Bool {
        guard let meta = readMeta(), let salt = Data(hexadecimal: meta.kdf.salt) else { throw VaultFailure.unreadableMetadata }
        return try verifies(derive(candidate, salt: salt, parameters: meta.kdf.parameters), meta.verifier, Self.verifierPlaintext)
    }

    func issueRecoveryKey() throws -> String? {
        guard let dataKey else { throw VaultFailure.locked }
        guard let wrappingKey else { return nil }
        guard var meta = readMeta() else { throw VaultFailure.unreadableMetadata }
        var recoveryBytes = try crypto.randomBytes(Self.recoveryLength)
        defer { recoveryBytes.erase() }
        let salt = try crypto.randomBytes(Self.saltLength)
        var recoveryKek = try crypto.hkdf(recoveryBytes, salt: salt, info: Self.recoveryInfo, length: Self.keyLength)
        defer { recoveryKek.erase() }
        meta.recovery = try dataKey.withData { try seal(recoveryKek, $0) }
        meta.recoverySalt = salt.hexadecimal
        meta.recoveryKekWrapped = try wrappingKey.withData { try seal($0, recoveryKek) }
        try writeMeta(meta)
        return Self.formatRecoveryKey(recoveryBytes)
    }

    func withDataKey<Result>(_ body: (Data) throws -> Result) throws -> Result {
        guard let dataKey else { throw VaultFailure.locked }
        return try dataKey.withData(body)
    }

    func withDataKey<Result>(generation: Int, _ body: (Data) throws -> Result) throws -> Result? {
        guard let meta = currentMeta else { return nil }
        guard let dataKey else { throw VaultFailure.locked }
        if generation == meta.generation { return try dataKey.withData(body) }
        guard generation == meta.previousGeneration, let previousDataKey else { return nil }
        return try previousDataKey.withData(body)
    }

    func beginRotation() throws -> RotationHandle? {
        guard let meta = readMeta() else { return nil }
        if dataKey == nil { throw VaultFailure.locked }
        guard wrappingKey != nil else { return nil }
        if meta.previousWrappedDek != nil { return pendingRotation }
        guard meta.generation < Int(Int32.max) else { return nil }
        var newKey = try crypto.randomBytes(Self.keyLength)
        defer { newKey.erase() }
        return try rotate(meta, to: newKey, generation: meta.generation + 1)
    }

    func adoptRotatedKey(_ newKey: Data, generation: Int) throws -> RotationHandle? {
        guard newKey.count == Self.keyLength, let meta = readMeta() else { return nil }
        if dataKey == nil { throw VaultFailure.locked }
        guard generation > meta.generation, meta.previousWrappedDek == nil else { return nil }
        return try rotate(meta, to: newKey, generation: generation)
    }

    var canRotate: Bool { wrappingKey != nil }
    var canAdoptPairedKey: Bool { canRotate && pendingRotation == nil }

    func adoptPairedKey(
        _ newKey: Data, generation: Int, committed: () throws -> Data?, commit: (Data) throws -> Void
    ) throws {
        guard newKey.count == Self.keyLength, (0...Int(Int32.max)).contains(generation) else { throw VaultFailure.unreadableMetadata }
        guard let wrappingKey, dataKey != nil else { throw VaultFailure.locked }
        guard !exists(stagedPairing), var meta = readMeta(), meta.previousWrappedDek == nil else {
            throw VaultFailure.pairingRecoveryRequired
        }
        try wrappingKey.withData { kek in
            guard try rewrapRecovery(&meta, kek, newKey) else { throw VaultFailure.unreadableMetadata }
            meta.wrappedDek = try seal(kek, newKey)
        }
        meta.generation = generation
        meta.state = LockState()
        let contents = meta.json.encoded
        try DurableFile.replace(stagedPairing, with: contents, temporary: temporaryFile())
        do {
            try commit(pairingDigest(contents))
        } catch {
            try recoverPairing(committed: committed())
            throw error
        }
        try DurableFile.move(stagedPairing, to: metaFile)
        DurableFile.synchronizeDirectory(directory.url)
        cached = meta
        dataKey?.erase()
        dataKey = SecretBytes(copying: newKey)
    }

    func recoverPairing(committed: Data?) throws {
        guard exists(stagedPairing) else {
            guard let committed else { return }
            guard let contents = try? Data(contentsOf: metaFile), try pairingDigest(contents) == committed else {
                throw VaultFailure.pairingRecoveryRequired
            }
            return
        }
        if let committed {
            guard try pairingDigest(Data(contentsOf: stagedPairing)) == committed else { throw VaultFailure.pairingRecoveryRequired }
            try DurableFile.move(stagedPairing, to: metaFile)
        } else {
            try FileManager.default.removeItem(at: stagedPairing)
        }
        DurableFile.synchronizeDirectory(directory.url)
        lock()
        cached = nil
    }

    func completeRotation() throws {
        guard var meta = readMeta(), meta.previousWrappedDek != nil else { return }
        meta.previousWrappedDek = nil
        meta.previousGeneration = nil
        try writeMeta(meta)
        previousDataKey?.erase()
        previousDataKey = nil
    }

    func setDuressPassword(_ password: String) throws -> DuressChange {
        guard !password.isEmpty else { throw VaultFailure.invalidPassword }
        guard var meta = readMeta() else { throw VaultFailure.notInitialized }
        guard try !isMasterPassword(password) else { return .matchesMasterPassword }
        let salt = try crypto.randomBytes(Self.saltLength)
        let kek = try derive(password, salt: salt, parameters: parameters)
        meta.duressKdf = configuration(salt)
        meta.duressVerifier = try kek.withData { try seal($0, Self.duressPlaintext) }
        try writeMeta(meta)
        return .saved
    }

    func clearDuressPassword() throws {
        guard var meta = readMeta() else { return }
        meta.duressKdf = nil
        meta.duressVerifier = nil
        try writeMeta(meta)
    }

    func takeDuressRemovalNotice() -> Bool {
        defer { removedDuressPassword = false }
        return removedDuressPassword
    }

    func isDuressPassword(_ candidate: String) -> Bool {
        guard let meta = currentMeta, let kdf = meta.duressKdf, let verifier = meta.duressVerifier,
              let salt = Data(hexadecimal: kdf.salt),
              let kek = try? derive(candidate, salt: salt, parameters: kdf.parameters)
        else { return false }
        return (try? verifies(kek, verifier, Self.duressPlaintext)) ?? false
    }

    func setAutoLockSeconds(_ seconds: Int) throws {
        try updatePolicy { $0.autoLockSeconds = seconds }
    }

    func setClipboardClearEnabled(_ enabled: Bool) throws {
        try updatePolicy { $0.clipboardClear = enabled }
    }

    func setScreenshotBlockingEnabled(_ enabled: Bool) throws {
        try updatePolicy { $0.screenshotBlocking = enabled }
    }

    func destroyKeyMaterial() -> KeyMaterialDestruction {
        lock()
        cached = nil
        let primaries = [metaFile, stagedPairing].filter(exists)
        let targets = primaries + keyCopies()
        let unreadable = targets.map(DurableFile.overwriteWithZeros)
        let aside = primaries.map(moveAside)
        for file in aside + keyCopies() where exists(file) { unlink(file.path) }
        DurableFile.synchronizeDirectory(directory.url)
        let primaryGone = !exists(metaFile) && !exists(stagedPairing)
        let leftovers = keyCopies().allSatisfy(DurableFile.containsOnlyZeros)
        return KeyMaterialDestruction(
            inaccessible: primaryGone && leftovers && !unreadable.contains(false),
            removed: !keyMaterialRemains
        )
    }

    func removeDatabaseFiles() -> Bool {
        for file in databaseFiles where exists(file) {
            _ = DurableFile.overwriteWithZeros(file)
            unlink(file.path)
        }
        DurableFile.synchronizeDirectory(directory.url)
        return !databaseFiles.contains(where: exists)
    }

    var keyMaterialRemains: Bool {
        exists(metaFile) || exists(stagedPairing) || !keyCopies().isEmpty
    }

    private var databaseFiles: [URL] {
        ["", "-wal", "-shm", "-journal"].map { directory.file(Self.databaseName + $0) }
    }

    private var currentMeta: VaultMeta? { cached ?? readMeta() }

    private func rotate(_ meta: VaultMeta, to newKey: Data, generation: Int) throws -> RotationHandle? {
        guard let dataKey, let wrappingKey else { return nil }
        let current = try dataKey.duplicate()
        var updated = meta
        let prepared = try wrappingKey.withData { kek -> Bool in
            guard try rewrapRecovery(&updated, kek, newKey) else { return false }
            updated.wrappedDek = try seal(kek, newKey)
            updated.previousWrappedDek = try current.withData { try seal(kek, $0) }
            return true
        }
        guard prepared else { return nil }
        updated.generation = generation
        updated.previousGeneration = meta.generation
        try writeMeta(updated)
        previousDataKey?.erase()
        previousDataKey = current
        dataKey.erase()
        self.dataKey = SecretBytes(copying: newKey)
        return RotationHandle(previousGeneration: meta.generation, newGeneration: generation)
    }

    private func rewrapRecovery(_ meta: inout VaultMeta, _ kek: Data, _ newKey: Data) throws -> Bool {
        guard meta.recovery != nil else { return true }
        guard let wrapped = meta.recoveryKekWrapped, var recoveryKek = open(kek, wrapped) else { return false }
        defer { recoveryKek.erase() }
        meta.recovery = try seal(recoveryKek, newKey)
        return true
    }

    private func pairingDigest(_ contents: Data) throws -> Data {
        try CoreCrypto.blake2b256(Data("wault-pair-v2-local-commit".utf8) + contents)
    }

    private func updatePolicy(_ change: (inout VaultPolicy) -> Void) throws {
        guard var meta = readMeta() else { throw VaultFailure.notInitialized }
        change(&meta.policy)
        try writeMeta(meta)
    }

    private func install(dataKey newKey: SecretBytes, previous: SecretBytes?, wrappingKey newWrappingKey: SecretBytes?) {
        lock()
        dataKey = newKey
        previousDataKey = previous
        wrappingKey = newWrappingKey
    }

    private func derive(_ password: String, salt: Data, parameters: Argon2Parameters) throws -> SecretBytes {
        var bytes = Data(password.utf8)
        defer { bytes.erase() }
        return try CoreCrypto.argon2id(password: bytes, salt: salt, parameters: parameters)
    }

    private func configuration(_ salt: Data) -> KdfConfiguration {
        KdfConfiguration(
            memoryKib: parameters.memoryKib,
            iterations: parameters.iterations,
            parallelism: parameters.parallelism,
            salt: salt.hexadecimal
        )
    }

    private func verifies(_ kek: SecretBytes, _ blob: SealedBlob, _ expected: Data) throws -> Bool {
        try kek.withData { key in open(key, blob).map { ConstantTime.equals($0, expected) } ?? false }
    }

    private func openSecret(_ kek: SecretBytes, _ blob: SealedBlob) throws -> SecretBytes? {
        try kek.withData { key in
            guard var plaintext = open(key, blob) else { return nil }
            return SecretBytes(consuming: &plaintext)
        }
    }

    private func seal(_ key: Data, _ plaintext: Data) throws -> SealedBlob {
        let nonce = try crypto.randomBytes(Envelope.nonceLength)
        return SealedBlob(
            nonce: nonce.hexadecimal,
            ciphertext: try crypto.seal(plaintext, key: key, nonce: nonce).hexadecimal
        )
    }

    private func open(_ key: Data, _ blob: SealedBlob) -> Data? {
        guard let nonce = Data(hexadecimal: blob.nonce), let ciphertext = Data(hexadecimal: blob.ciphertext) else { return nil }
        return crypto.open(ciphertext, key: key, nonce: nonce)
    }

    private func lockout(after attempts: Int) -> Int64 {
        let seconds: Int64 = switch attempts {
        case ..<3: 0
        case 3: 5
        case 4: 15
        case 5: 30
        case 6: 60
        case 7: 5 * 60
        case 8: 15 * 60
        case 9: 60 * 60
        default: 24 * 60 * 60
        }
        return seconds == 0 ? 0 : now() + seconds * 1000
    }

    private func readMeta() -> VaultMeta? {
        guard let contents = try? Data(contentsOf: metaFile) else { return nil }
        return try? JSONDecoder().decode(VaultMeta.self, from: contents)
    }

    private func writeMeta(_ meta: VaultMeta) throws {
        try DurableFile.replace(metaFile, with: meta.json.encoded, temporary: temporaryFile())
        cached = meta
    }

    private func temporaryFile() -> URL {
        directory.file(Self.copyPrefix + UUID().uuidString.lowercased() + Self.copySuffix)
    }

    private func moveAside(_ file: URL) -> URL {
        let aside = temporaryFile()
        return (try? DurableFile.move(file, to: aside)) == nil ? file : aside
    }

    private func keyCopies() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.url.path)) ?? []
        return names.filter { $0.hasPrefix(Self.copyPrefix) && $0.hasSuffix(Self.copySuffix) }.map(directory.file)
    }

    private func exists(_ file: URL) -> Bool {
        FileManager.default.fileExists(atPath: file.path)
    }

    private static func formatRecoveryKey(_ bytes: Data) -> String {
        let characters = Array(Base32.encode(bytes))
        return stride(from: 0, to: characters.count, by: 4)
            .map { String(characters[$0..<min($0 + 4, characters.count)]) }
            .joined(separator: "-")
    }
}

extension KdfConfiguration {
    var parameters: Argon2Parameters {
        Argon2Parameters(memoryKib: memoryKib, iterations: iterations, parallelism: parallelism)
    }
}
