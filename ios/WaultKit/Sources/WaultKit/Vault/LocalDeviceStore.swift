import Foundation
import StadeCrypto

struct LocalDevice {
    let id: String
    let label: String
    let platform: String
    let signing: CoreKeyPair
    let agreement: CoreKeyPair
}

final class LocalDeviceStore {
    private static let identifierKey = "device.id"
    private static let labelKey = "device.label"
    private static let signingKey = "device.signingKeys"
    private static let agreementKey = "device.agreementKeys"
    static let sealedKeys = [signingKey, agreementKey]

    private let database: WaultDatabase
    private let vault: FileVault
    private let secretBox: SecretBox
    private let crypto: WaultCrypto
    private let platform: String
    private let defaultLabel: String
    private var cached: LocalDevice?

    init(database: WaultDatabase, vault: FileVault, crypto: WaultCrypto, platform: String, defaultLabel: String) {
        self.database = database
        self.vault = vault
        self.crypto = crypto
        self.platform = platform
        self.defaultLabel = defaultLabel
        secretBox = SecretBox(crypto: crypto)
    }

    func forget() {
        cached?.signing.privateKey.erase()
        cached?.agreement.privateKey.erase()
        cached = nil
    }

    func device() throws -> LocalDevice {
        if let cached { return cached }
        let device: LocalDevice
        if let stored = try database.value(Self.identifierKey) {
            guard let signing = try readPair(Self.signingKey), let agreement = try readPair(Self.agreementKey) else {
                throw VaultFailure.unreadableMetadata
            }
            let label = try database.value(Self.labelKey).map { String(decoding: $0, as: UTF8.self) }
            device = LocalDevice(
                id: String(decoding: stored, as: UTF8.self),
                label: label ?? defaultLabel,
                platform: platform,
                signing: signing,
                agreement: agreement
            )
        } else {
            device = try provision()
        }
        cached = device
        return device
    }

    private func provision() throws -> LocalDevice {
        let device = LocalDevice(
            id: try crypto.randomIdentifier(),
            label: defaultLabel,
            platform: platform,
            signing: try CoreCrypto.generateEd25519(),
            agreement: try CoreCrypto.generateX25519()
        )
        try vault.withDataKey { try write(device, dataKey: $0, generation: vault.keyGeneration) }
        return device
    }

    func write(_ device: LocalDevice, dataKey: Data, generation: Int) throws {
        try database.transaction {
            try database.setValue(Data(device.id.utf8), for: Self.identifierKey)
            try database.setValue(Data(device.label.utf8), for: Self.labelKey)
            for (pair, key) in [(device.signing, Self.signingKey), (device.agreement, Self.agreementKey)] {
                var payload = Data([UInt8(pair.publicKey.count)]) + pair.publicKey
                try pair.privateKey.withData { payload.append($0) }
                defer { payload.erase() }
                try database.setValue(
                    try secretBox.seal(payload, dataKey: dataKey, generation: generation, domain: .deviceKeys, label: key), for: key
                )
            }
        }
    }

    private func readPair(_ key: String) throws -> CoreKeyPair? {
        guard let sealed = try database.value(key), let generation = Envelope(sealed)?.generation,
              var plaintext = try vault.withDataKey(generation: generation, {
                  secretBox.open(sealed, dataKey: $0, domain: .deviceKeys, label: key)
              }) ?? nil
        else { return nil }
        defer { plaintext.erase() }
        guard let split = plaintext.first.map(Int.init), plaintext.count > 1 + split else { return nil }
        var privateKey = Data(plaintext[(1 + split)...])
        return CoreKeyPair(publicKey: Data(plaintext[1..<(1 + split)]), privateKey: SecretBytes(consuming: &privateKey))
    }
}
