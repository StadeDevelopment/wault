import Foundation
import StadeCrypto
@testable import WaultKit

enum Golden {
    static let root = Bundle.module.url(forResource: "Golden", withExtension: nil)!

    static func load<Value: Decodable>(_ name: String, as type: Value.Type) throws -> Value {
        try JSONDecoder().decode(type, from: Data(contentsOf: root.appendingPathComponent(name + ".json")))
    }

    static func copyVault(_ name: String) throws -> URL {
        let target = try temporaryDirectory()
        try FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: root.appendingPathComponent("vaults/" + name), to: target)
        return target
    }
}

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("wault-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

let fastParameters = Argon2Parameters(memoryKib: 1024, iterations: 1, parallelism: 1)

extension Data {
    init(hex: String) { self = Data(hexadecimal: hex)! }
}

final class DeterministicRandom: @unchecked Sendable {
    private let seed: Data
    private let lock = NSLock()
    private var block: UInt64 = 0
    private var buffer = Data()

    init(_ seed: String) { self.seed = Data(seed.utf8) }

    func next(_ count: Int) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        while buffer.count < count {
            buffer.append(try CoreCrypto.blake2b256(seed + withUnsafeBytes(of: block.bigEndian) { Data($0) }))
            block += 1
        }
        let output = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return output
    }

    static func crypto(_ seed: String) -> WaultCrypto {
        let source = DeterministicRandom(seed)
        return WaultCrypto { try source.next($0) }
    }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64

    init(_ value: Int64 = 1_766_600_000_000) { self.value = value }

    var now: Int64 { lock.withLock { value } }
    func advance(_ milliseconds: Int64) { lock.withLock { value += milliseconds } }
}

struct GoldenSecret: Decodable {
    let secret: String
    let issuer: String
    let account: String
    let digits: Int
    let period: Int
    let algorithm: String

    var value: TotpSecret {
        TotpSecret(
            secret: secret, issuer: issuer, account: account, digits: digits,
            periodSeconds: period, algorithm: TotpAlgorithm(rawValue: algorithm.uppercased())!
        )
    }
}

struct GoldenVaults: Decodable {
    struct Record: Decodable {
        let id: String
        let revision: Int64
        let createdAt: Int64
        let updatedAt: Int64
        let folderId: String?
        let favorite: Bool
        let title: String
        let type: String
    }

    struct State: Decodable {
        let vaultId: String
        let recoveryKey: String
        let dataKey: String
        let generation: Int
        let deviceId: String
        let signingPublic: String
        let folderId: String
        let items: [Record]
    }

    struct Setup: Decodable {
        let seed: String
        let vaultId: String
        let recoveryKey: String
        let dataKey: String
        let file: String
    }

    let master: String
    let changed: String
    let duress: String
    let plain: State
    let rotated: State
    let setupOnly: Setup

    static func load() throws -> GoldenVaults { try Golden.load("vaults", as: GoldenVaults.self) }
}

extension LoginContent {
    init(title: String, username: String = "", password: String = "", notes: String = "", uris: [MatchableUri] = []) {
        self.init(title: title)
        self.username = username
        self.password = password
        self.notes = notes
        self.uris = uris
    }
}

extension VaultSession {
    var keyGeneration: Int { vault.keyGeneration }

    func deviceId() throws -> String { try device.device().id }

    func folderRows() throws -> [RecordRow] { try database.records(.folder, includingDeleted: true) }

    func keyBytes() throws -> Data { try vault.withDataKey { Data($0) } }
}
