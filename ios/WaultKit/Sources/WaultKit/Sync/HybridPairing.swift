import Foundation
import StadeCrypto

enum PairingRole: UInt8 {
    case host = 0
    case joiner = 1

    var other: PairingRole { self == .host ? .joiner : .host }
}

enum PairingWire {
    static let hello = Data("WAULT-PAIR/2".utf8)
    static let legacyHello = Data("WAULT-PAIR/1".utf8)
    static let updateRequired = Data("WAULT-PAIR-UPDATE-REQUIRED".utf8)
    static let declined = Data([0])

    static func frame(_ domain: String, _ fields: Data...) -> Data {
        ([Data(domain.utf8)] + fields).reduce(into: Data()) { frame, field in
            frame.append(bigEndian(field.count))
            frame.append(field)
        }
    }

    static func bigEndian(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }

    fileprivate static func body(of frame: Data, kind: UInt8, count: Int) -> Data? {
        let header = hello + Data([kind])
        guard frame.count == header.count + count, frame.prefix(header.count) == header else { return nil }
        return Data(frame.dropFirst(header.count))
    }
}

struct HybridOffer: Equatable {
    private static let kind: UInt8 = 1
    private static let version: UInt8 = 2
    static let kemKeySize = 1184

    let role: PairingRole
    let nonce: Data
    let agreementKey: Data
    let kemKey: Data
    let ratchetKemKey: Data

    var wire: Data {
        PairingWire.hello + Data([Self.kind, role.rawValue]) + nonce + agreementKey + kemKey + ratchetKemKey
    }

    fileprivate var transcript: Data {
        PairingWire.frame("wault-pair-v2-offer", Data([Self.version, role.rawValue]), nonce, agreementKey, kemKey, ratchetKemKey)
    }
}

extension HybridOffer {
    init?(wire: Data) {
        guard let body = PairingWire.body(of: wire, kind: Self.kind, count: 65 + 2 * Self.kemKeySize),
              let role = PairingRole(rawValue: body[0])
        else { return nil }
        self.init(
            role: role,
            nonce: Data(body[1..<33]),
            agreementKey: Data(body[33..<65]),
            kemKey: Data(body[65..<(65 + Self.kemKeySize)]),
            ratchetKemKey: Data(body.suffix(Self.kemKeySize))
        )
    }
}

struct HybridContribution: Equatable {
    private static let kind: UInt8 = 2
    private static let ciphertextSize = 1088
    private static let signatureSize = 64

    let ciphertext: Data
    let signature: Data

    var wire: Data { PairingWire.hello + Data([Self.kind]) + ciphertext + signature }
}

extension HybridContribution {
    init?(wire: Data) {
        guard let body = PairingWire.body(of: wire, kind: Self.kind, count: Self.ciphertextSize + Self.signatureSize) else { return nil }
        self.init(ciphertext: Data(body.prefix(Self.ciphertextSize)), signature: Data(body.suffix(Self.signatureSize)))
    }
}

enum HybridPairingError: Error {
    case invalidPeer
    case outOfOrder
}

struct PairingKeySource {
    var random: (Int) throws -> Data = { try CoreCrypto.randomBytes($0) }
    var agreement: () throws -> CoreKeyPair = { try CoreCrypto.generateX25519() }
    var kem: () throws -> CoreKeyPair = { try CoreCrypto.generateMLKEM768() }
    var encapsulate: (Data) throws -> (ciphertext: Data, secret: Data) = { peer in
        let result = try CoreCrypto.encapsulateMLKEM768(peerPublicKey: peer)
        return (result.ciphertext, try result.sharedSecret.withData { Data($0) })
    }
}

final class HybridPairing {
    private struct Pending {
        let transcript: Data
        let peerRatchetKem: Data
        var shared: Data
        var secret: Data
        let ciphertext: Data
    }

    let offer: HybridOffer
    private let local: LocalDevice
    private let peerSigningKey: Data
    private let peerAgreementKey: Data
    private let context: Data
    private let keys: PairingKeySource
    private let ephemeral: CoreKeyPair
    private let kem: CoreKeyPair
    private let ratchetKem: CoreKeyPair
    private var pending: Pending?
    private var started = false

    static func context(host: PairingOffer, joiner: PairingOffer, linkBinding: Data?) -> Data {
        let hostMetadata = host.metadata
        let link = linkBinding.map { Data("wault-lan-pair-v2".utf8) + $0 } ?? Data()
        return link + PairingWire.bigEndian(hostMetadata.count).suffix(2) + hostMetadata + joiner.metadata
    }

    init(role: PairingRole, local: LocalDevice, peer: PairingOffer, context: Data, keys: PairingKeySource = PairingKeySource()) throws {
        self.local = local
        self.context = context
        self.keys = keys
        peerSigningKey = peer.signingKey
        peerAgreementKey = peer.agreementKey
        ephemeral = try keys.agreement()
        kem = try keys.kem()
        ratchetKem = try keys.kem()
        offer = HybridOffer(
            role: role,
            nonce: try keys.random(32),
            agreementKey: ephemeral.publicKey,
            kemKey: kem.publicKey,
            ratchetKemKey: ratchetKem.publicKey
        )
    }

    deinit {
        pending?.shared.erase()
        pending?.secret.erase()
    }

    func contribute(_ peer: HybridOffer) throws -> HybridContribution {
        guard !started else { throw HybridPairingError.outOfOrder }
        started = true
        guard peer.role == offer.role.other, peerSigningKey != local.signing.publicKey else { throw HybridPairingError.invalidPeer }
        let own = [local.signing.publicKey, local.agreement.publicKey], other = [peerSigningKey, peerAgreementKey]
        let isHost = offer.role == .host
        let identities = isHost ? own + other : other + own
        let transcript = PairingWire.frame(
            "wault-pair-v2-transcript", identities[0], identities[1], identities[2], identities[3],
            isHost ? offer.transcript : peer.transcript, isHost ? peer.transcript : offer.transcript, context
        )
        var shared = try CoreCrypto.agreeX25519(privateKey: ephemeral.privateKey, peerPublicKey: peer.agreementKey).withData { Data($0) }
        guard shared.count == 32, shared.contains(where: { $0 != 0 }) else {
            shared.erase()
            throw HybridPairingError.invalidPeer
        }
        let (ciphertext, secret) = try keys.encapsulate(peer.kemKey)
        pending = Pending(
            transcript: transcript, peerRatchetKem: peer.ratchetKemKey, shared: shared, secret: secret, ciphertext: ciphertext
        )
        return HybridContribution(
            ciphertext: ciphertext,
            signature: try CoreCrypto.signEd25519(
                privateKey: local.signing.privateKey, message: Self.statement(offer.role, transcript, ciphertext)
            )
        )
    }

    func finish(_ peer: HybridContribution) throws -> PairingSecrets {
        guard var state = pending else { throw HybridPairingError.outOfOrder }
        pending = nil
        defer {
            state.shared.erase()
            state.secret.erase()
        }
        guard CoreCrypto.verifyEd25519(
            publicKey: peerSigningKey,
            message: Self.statement(offer.role.other, state.transcript, peer.ciphertext),
            signature: peer.signature
        ) else { throw HybridPairingError.invalidPeer }
        var incoming = try CoreCrypto.decapsulateMLKEM768(privateKey: kem.privateKey, ciphertext: peer.ciphertext).withData { Data($0) }
        defer { incoming.erase() }
        let isHost = offer.role == .host
        let transcript = try CoreCrypto.blake2b256(PairingWire.frame(
            "wault-pair-v2-finish", state.transcript,
            isHost ? state.ciphertext : peer.ciphertext, isHost ? peer.ciphertext : state.ciphertext
        ))
        var material = state.shared + (isHost ? state.secret + incoming : incoming + state.secret)
        defer { material.erase() }
        return PairingSecrets(
            key: try CoreCrypto.hkdfSHA256(secret: material, salt: transcript, info: Data("wault-pair-v2-session".utf8), length: 32),
            transcript: transcript,
            role: offer.role,
            agreement: local.agreement,
            peerAgreementKey: peerAgreementKey,
            ratchetKem: ratchetKem,
            peerRatchetKem: state.peerRatchetKem
        )
    }

    private static func statement(_ role: PairingRole, _ transcript: Data, _ ciphertext: Data) -> Data {
        PairingWire.frame("wault-pair-v2-contribution", Data([role.rawValue]), transcript, ciphertext)
    }
}

final class PairingSecrets {
    enum Purpose: String {
        case persistentPeer = "persistent-peer"
        case receipt = "joiner-receipt"
        case ratchetRoot = "ratchet-root"
        case vaultTransfer = "vault-transfer"
    }

    static let sealedKeySize = 60

    let peerRatchetKem: Data
    private var key: Data
    private let transcript: Data
    private let role: PairingRole
    private let agreement: CoreKeyPair
    private let peerAgreementKey: Data
    private let ratchetKem: CoreKeyPair
    private var approved = false
    private var confirmed = false

    init(
        key: Data, transcript: Data, role: PairingRole, agreement: CoreKeyPair,
        peerAgreementKey: Data, ratchetKem: CoreKeyPair, peerRatchetKem: Data
    ) {
        self.key = key
        self.transcript = transcript
        self.role = role
        self.agreement = agreement
        self.peerAgreementKey = peerAgreementKey
        self.ratchetKem = ratchetKem
        self.peerRatchetKem = peerRatchetKem
    }

    deinit { key.erase() }

    func comparisonCode() throws -> String {
        try derive("local-comparison").prefix(8).hexadecimal
    }

    func matches(comparisonCode entered: String) throws -> Bool {
        let digits = entered.lowercased().utf8.filter { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
        return ConstantTime.equals(Data(digits), Data(try comparisonCode().utf8))
    }

    func approve() { approved = true }

    func confirmation() throws -> Data {
        guard approved else { throw HybridPairingError.outOfOrder }
        return try confirmation(of: role)
    }

    func confirmPeer(_ proof: Data) throws -> Bool {
        guard approved else { throw HybridPairingError.outOfOrder }
        confirmed = ConstantTime.equals(try confirmation(of: role.other), proof)
        return confirmed
    }

    func secret(_ purpose: Purpose) throws -> Data {
        guard confirmed else { throw HybridPairingError.outOfOrder }
        return try derive(purpose.rawValue)
    }

    func ratchet() throws -> RatchetState {
        var root = try secret(.ratchetRoot)
        defer { root.erase() }
        return try DoubleRatchet.start(
            rootSeed: root, own: agreement, peerPublic: peerAgreementKey, initiator: role == .host,
            ownKem: ratchetKem, peerKemPublic: peerRatchetKem
        )
    }

    func seal(dataKey: Data, generation: Int, nonce: Data) throws -> Data {
        guard role == .host else { throw HybridPairingError.outOfOrder }
        var transfer = try secret(.vaultTransfer)
        defer { transfer.erase() }
        return try nonce + CoreCrypto.sealChaCha20Poly1305(
            key: transfer, nonce: nonce, plaintext: dataKey, associatedData: transferContext(generation)
        )
    }

    func open(sealedKey: Data, generation: Int) throws -> Data? {
        guard role == .joiner else { throw HybridPairingError.outOfOrder }
        guard sealedKey.count == Self.sealedKeySize, generation >= 0 else { return nil }
        var transfer = try secret(.vaultTransfer)
        defer { transfer.erase() }
        return CoreCrypto.openChaCha20Poly1305(
            key: transfer, nonce: Data(sealedKey.prefix(12)), ciphertext: Data(sealedKey.dropFirst(12)),
            associatedData: transferContext(generation)
        )
    }

    private func confirmation(of role: PairingRole) throws -> Data {
        try derive(role == .host ? "confirm-host" : "confirm-joiner")
    }

    private func transferContext(_ generation: Int) -> Data {
        PairingWire.frame("wault-pair-v2-vault-transfer", transcript, PairingWire.bigEndian(generation))
    }

    private func derive(_ label: String) throws -> Data {
        try CoreCrypto.hkdfSHA256(secret: key, salt: transcript, info: Data("wault-pair-v2-\(label)".utf8), length: 32)
    }
}
