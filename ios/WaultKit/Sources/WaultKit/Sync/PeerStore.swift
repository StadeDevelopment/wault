import Foundation
import StadeCrypto

public struct PairedDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let platform: String
    public let address: String?
    let onion: String?
    public let lastSyncedAt: Int64
    public let revoked: Bool
}

struct PeerDevice {
    let id: String
    let signingKey: Data
    let agreementKey: Data
    let lanAddress: String?
    let keyGeneration: Int
}

final class PeerStore {
    static let commitKey = "pairing.v2.commit"
    private static let rootVersion: UInt8 = 2
    private static let rootSize = 1 + 32 + HybridOffer.kemKeySize

    private let database: WaultDatabase
    private let vault: FileVault
    private let secretBox: SecretBox
    private let device: LocalDeviceStore
    private let now: () -> Int64

    init(database: WaultDatabase, vault: FileVault, crypto: WaultCrypto, device: LocalDeviceStore, now: @escaping () -> Int64) {
        self.database = database
        self.vault = vault
        self.device = device
        self.now = now
        secretBox = SecretBox(crypto: crypto)
    }

    func pairedDevices() throws -> [PairedDevice] {
        try database.devices().sorted { $0.pairedAt < $1.pairedAt }.map { row in
            PairedDevice(
                id: row.id, label: row.label, platform: row.platform, address: row.lanAddress, onion: row.onionAddress,
                lastSyncedAt: row.lastSyncedAt, revoked: row.revoked
            )
        }
    }

    func peer(_ id: String) throws -> PeerDevice? {
        guard let row = try database.device(id), !row.revoked, var root = try openRoot(row) else { return nil }
        root.erase()
        return PeerDevice(
            id: row.id, signingKey: row.signingKey, agreementKey: row.agreementKey,
            lanAddress: row.lanAddress, keyGeneration: row.keyGeneration
        )
    }

    func canAdoptVault() throws -> Bool {
        try database.records(.item, includingDeleted: true).isEmpty && database.records(.folder, includingDeleted: true).isEmpty
            && database.devices().isEmpty
    }

    func isEligible(_ offer: PairingOffer) throws -> Bool {
        try database.device(offer.deviceId).map { Self.matches($0, offer) } ?? true
    }

    func knows(_ offer: PairingOffer) throws -> Bool {
        try database.device(offer.deviceId).map { Self.matches($0, offer) } ?? false
    }

    func wasRemoved(_ offer: PairingOffer) throws -> Bool {
        try database.device(offer.deviceId).map { $0.revoked && Self.belongs($0, offer) } ?? false
    }

    func remember(_ offer: PairingOffer, root: Data, kem: Data, ratchet: RatchetState, isInitiator: Bool) throws {
        try database.transaction {
            guard try isEligible(offer) || wasRemoved(offer) else { throw HybridPairingError.invalidPeer }
            try vault.withDataKey {
                try write(offer, root, kem, ratchet, isInitiator: isInitiator, dataKey: $0, generation: vault.keyGeneration)
            }
        }
    }

    func adopt(dataKey: Data, generation: Int, from offer: PairingOffer, root: Data, kem: Data, ratchet: RatchetState) throws {
        let local = try device.device()
        try vault.adoptPairedKey(dataKey, generation: generation, committed: { try database.value(Self.commitKey) }) { marker in
            try database.transaction {
                guard try canAdoptVault() else { throw HybridPairingError.invalidPeer }
                try write(offer, root, kem, ratchet, isInitiator: false, dataKey: dataKey, generation: generation)
                try device.write(local, dataKey: dataKey, generation: generation)
                try database.setValue(marker, for: Self.commitKey)
            }
        }
        try database.removeValue(Self.commitKey)
    }

    func seal(_ message: SyncMessage, for peer: PeerDevice) throws -> Data? {
        guard var state = try ratchet(peer.id) else { return nil }
        var plaintext = message.encoded
        defer { plaintext.erase() }
        let frame = try DoubleRatchet.encrypt(&state, plaintext, associatedData: associatedData(peer))
        try persist(state, for: peer.id)
        return frame
    }

    func open(_ frame: Data, from peer: PeerDevice) throws -> SyncMessage? {
        guard var state = try ratchet(peer.id),
              var plaintext = DoubleRatchet.decrypt(&state, frame, associatedData: try associatedData(peer), requirePostQuantum: true)
        else { return nil }
        defer { plaintext.erase() }
        try persist(state, for: peer.id)
        return try? SyncMessage(decoding: plaintext)
    }

    func setKeyGeneration(_ generation: Int, of id: String) throws {
        try update(id) { $0.keyGeneration = generation }
    }

    func setAddresses(_ id: String, lan: String?, onion: String?) throws {
        try update(id) { row in
            row.lanAddress = lan ?? row.lanAddress
            row.onionAddress = onion ?? row.onionAddress
        }
    }

    func markSynced(_ id: String) throws {
        try update(id) { $0.lastSyncedAt = now() }
    }

    func revoke(_ id: String) throws {
        try database.transaction {
            try update(id) { $0.revoked = true }
            try database.removeRatchetSession(id)
            try database.setCursor(SyncCursor(pulled: 0, pushed: 0), for: id)
        }
    }

    private func update(_ id: String, _ change: (inout DeviceRow) -> Void) throws {
        guard var row = try database.device(id) else { return }
        change(&row)
        try database.upsert(row)
    }

    private static func matches(_ row: DeviceRow, _ offer: PairingOffer) -> Bool {
        !row.revoked && belongs(row, offer)
    }

    private static func belongs(_ row: DeviceRow, _ offer: PairingOffer) -> Bool {
        row.signingKey == offer.signingKey && row.agreementKey == offer.agreementKey
    }

    private func write(
        _ offer: PairingOffer, _ root: Data, _ kem: Data, _ ratchet: RatchetState,
        isInitiator: Bool, dataKey: Data, generation: Int
    ) throws {
        var record = Data([Self.rootVersion]) + root + kem
        var state = ratchet.encoded
        defer {
            record.erase()
            state.erase()
        }
        guard record.count == Self.rootSize else { throw HybridPairingError.invalidPeer }
        let existing = try database.device(offer.deviceId)
        try database.upsert(DeviceRow(
            id: offer.deviceId,
            label: existing?.label ?? offer.label,
            platform: existing?.platform ?? offer.platform,
            signingKey: offer.signingKey,
            agreementKey: offer.agreementKey,
            sealedRootKey: try secretBox.seal(
                record, dataKey: dataKey, generation: generation, domain: .deviceRoot, label: offer.deviceId
            ),
            isInitiator: isInitiator,
            onionAddress: offer.onionAddress ?? existing?.onionAddress,
            lanAddress: offer.lanAddress ?? existing?.lanAddress,
            pairedAt: existing?.pairedAt ?? now(),
            lastSyncedAt: existing?.lastSyncedAt ?? 0,
            revoked: false,
            keyGeneration: generation
        ))
        try database.setRatchetSession(
            try secretBox.seal(state, dataKey: dataKey, generation: generation, domain: .ratchetState, label: offer.deviceId),
            updatedAt: now(), for: offer.deviceId
        )
    }

    private func openRoot(_ row: DeviceRow) throws -> Data? {
        guard var record = try open(row.sealedRootKey, .deviceRoot, row.id) else { return nil }
        defer { record.erase() }
        guard record.count == Self.rootSize, record.first == Self.rootVersion else { return nil }
        return Data(record[1..<33])
    }

    private func ratchet(_ id: String) throws -> RatchetState? {
        guard let session = try database.ratchetSession(id), var bytes = try open(session.state, .ratchetState, id) else { return nil }
        defer { bytes.erase() }
        guard let state = try? JSONDecoder().decode(RatchetState.self, from: bytes),
              state.sendChainKey != nil, state.recvChainKey != nil, !state.mlkemSendPriv.isEmpty, state.mlkemRecvPub != nil
        else { return nil }
        return state
    }

    private func persist(_ state: RatchetState, for id: String) throws {
        var bytes = state.encoded
        defer { bytes.erase() }
        let generation = vault.keyGeneration
        let sealed = try vault.withDataKey {
            try secretBox.seal(bytes, dataKey: $0, generation: generation, domain: .ratchetState, label: id)
        }
        try database.setRatchetSession(sealed, updatedAt: now(), for: id)
    }

    private func open(_ sealed: Data, _ domain: SecretDomain, _ label: String) throws -> Data? {
        guard let generation = Envelope(sealed)?.generation else { return nil }
        return try vault.withDataKey(generation: generation) {
            secretBox.open(sealed, dataKey: $0, domain: domain, label: label)
        } ?? nil
    }

    private func associatedData(_ peer: PeerDevice) throws -> Data {
        let own = try device.device().signing.publicKey
        return try CoreCrypto.blake2b256(own.lexicographicallyPrecedes(peer.signingKey) ? own + peer.signingKey : peer.signingKey + own)
    }
}
