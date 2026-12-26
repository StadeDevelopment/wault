import Foundation

struct SealedBlob: Codable, Equatable {
    let nonce: String
    let ciphertext: String

    var json: OrderedJSON {
        .object([("nonce", .string(nonce)), ("ciphertext", .string(ciphertext))])
    }
}

struct KdfConfiguration: Decodable, Equatable {
    var algorithm = "argon2id"
    let memoryKib: Int
    let iterations: Int
    let parallelism: Int
    let salt: String

    private enum Keys: String, CodingKey { case algorithm, memoryKib, iterations, parallelism, salt }

    init(memoryKib: Int, iterations: Int, parallelism: Int, salt: String) {
        self.memoryKib = memoryKib
        self.iterations = iterations
        self.parallelism = parallelism
        self.salt = salt
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        algorithm = try values.value(.algorithm, default: "argon2id")
        memoryKib = Int(try values.decode(Int32.self, forKey: .memoryKib))
        iterations = Int(try values.decode(Int32.self, forKey: .iterations))
        parallelism = Int(try values.decode(Int32.self, forKey: .parallelism))
        salt = try values.decode(String.self, forKey: .salt)
    }

    var json: OrderedJSON {
        .object([
            ("algorithm", .string(algorithm)),
            ("memoryKib", .number(memoryKib)),
            ("iterations", .number(iterations)),
            ("parallelism", .number(parallelism)),
            ("salt", .string(salt))
        ])
    }
}

struct VaultPolicy: Decodable, Equatable {
    var autoLockSeconds = 0
    var clipboardClear = true
    var screenshotBlocking = true

    private enum Keys: String, CodingKey { case autoLockSeconds, clipboardClear, screenshotBlocking }

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        autoLockSeconds = try values.number(.autoLockSeconds, default: 0)
        clipboardClear = try values.value(.clipboardClear, default: true)
        screenshotBlocking = try values.value(.screenshotBlocking, default: true)
    }

    var json: OrderedJSON {
        .object([
            ("autoLockSeconds", .number(autoLockSeconds)),
            ("clipboardClear", .boolean(clipboardClear)),
            ("screenshotBlocking", .boolean(screenshotBlocking))
        ])
    }
}

struct LockState: Decodable, Equatable {
    var failedAttempts = 0
    var lockoutUntilMillis: Int64 = 0

    private enum Keys: String, CodingKey { case failedAttempts, lockoutUntilMillis }

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        failedAttempts = try values.number(.failedAttempts, default: 0)
        lockoutUntilMillis = try values.value(.lockoutUntilMillis, default: 0)
    }

    var json: OrderedJSON {
        .object([("failedAttempts", .number(failedAttempts)), ("lockoutUntilMillis", .integer(lockoutUntilMillis))])
    }
}

struct VaultMeta: Decodable, Equatable {
    var version = 1
    let vaultId: String
    var kdf: KdfConfiguration
    var verifier: SealedBlob
    var wrappedDek: SealedBlob
    var generation = 0
    var previousWrappedDek: SealedBlob?
    var previousGeneration: Int?
    var recovery: SealedBlob?
    var recoverySalt: String?
    var recoveryKekWrapped: SealedBlob?
    var duressKdf: KdfConfiguration?
    var duressVerifier: SealedBlob?
    var policy = VaultPolicy()
    var state = LockState()

    private enum Keys: String, CodingKey {
        case version, vaultId, kdf, verifier, wrappedDek, generation, previousWrappedDek, previousGeneration
        case recovery, recoverySalt, recoveryKekWrapped, duressKdf, duressVerifier, policy, state
    }

    init(vaultId: String, kdf: KdfConfiguration, verifier: SealedBlob, wrappedDek: SealedBlob) {
        self.vaultId = vaultId
        self.kdf = kdf
        self.verifier = verifier
        self.wrappedDek = wrappedDek
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        version = try values.number(.version, default: 1)
        vaultId = try values.decode(String.self, forKey: .vaultId)
        kdf = try values.decode(KdfConfiguration.self, forKey: .kdf)
        verifier = try values.decode(SealedBlob.self, forKey: .verifier)
        wrappedDek = try values.decode(SealedBlob.self, forKey: .wrappedDek)
        generation = try values.number(.generation, default: 0)
        previousWrappedDek = try values.decodeIfPresent(SealedBlob.self, forKey: .previousWrappedDek)
        previousGeneration = try values.optionalNumber(.previousGeneration)
        recovery = try values.decodeIfPresent(SealedBlob.self, forKey: .recovery)
        recoverySalt = try values.decodeIfPresent(String.self, forKey: .recoverySalt)
        recoveryKekWrapped = try values.decodeIfPresent(SealedBlob.self, forKey: .recoveryKekWrapped)
        duressKdf = try values.decodeIfPresent(KdfConfiguration.self, forKey: .duressKdf)
        duressVerifier = try values.decodeIfPresent(SealedBlob.self, forKey: .duressVerifier)
        policy = try values.value(.policy, default: VaultPolicy())
        state = try values.value(.state, default: LockState())
    }

    var json: OrderedJSON {
        .object([
            ("version", .number(version)),
            ("vaultId", .string(vaultId)),
            ("kdf", kdf.json),
            ("verifier", verifier.json),
            ("wrappedDek", wrappedDek.json),
            ("generation", .number(generation)),
            ("previousWrappedDek", previousWrappedDek?.json ?? .null),
            ("previousGeneration", .optional(previousGeneration)),
            ("recovery", recovery?.json ?? .null),
            ("recoverySalt", .optional(recoverySalt)),
            ("recoveryKekWrapped", recoveryKekWrapped?.json ?? .null),
            ("duressKdf", duressKdf?.json ?? .null),
            ("duressVerifier", duressVerifier?.json ?? .null),
            ("policy", policy.json),
            ("state", state.json)
        ])
    }
}
