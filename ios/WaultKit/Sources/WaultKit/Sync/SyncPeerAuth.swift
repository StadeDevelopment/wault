import Foundation
import StadeCrypto

protocol SyncConnection: AnyObject, Sendable {
    var remoteHost: String? { get async }
    func send(_ frame: Data) async throws
    func receive() async throws -> Data?
    func linkBinding() async throws -> Data?
    func close() async
}

extension SyncConnection {
    func receive(within seconds: Double) async throws -> Data? {
        let deadline = closing(after: seconds)
        defer { deadline.cancel() }
        return try await receive()
    }

    func closing(after seconds: Double) -> Task<Void, any Error> {
        Task {
            try await Task.sleep(for: .seconds(seconds))
            await close()
        }
    }
}

enum SyncPeerError: Error {
    case invalidIdentifier
    case invalidLinkBinding
    case channelUsed
}

struct SyncIdentity: Sendable {
    let id: String
    let signingKey: SecretBytes
}

struct SyncPeer: Sendable {
    let id: String
    let signingKey: Data
}

struct SyncPeerAuth: Sendable {
    private static let prefix = Data("WAULT-SYNC/2".utf8)
    private static let proofDomain = Data("wault-sync-v2-peer-proof".utf8)
    private static let lanDomain = Data("wault-lan-auth-v1".utf8)
    private static let metadataInfo = Data("wault-sync-v2-metadata".utf8)
    private static let keySize = 32
    private static let signatureSize = 64

    var agreement: @Sendable () throws -> CoreKeyPair = { try CoreCrypto.generateX25519() }
    var random: @Sendable (Int) throws -> Data = { try CoreCrypto.randomBytes($0) }

    func initiate(_ connection: any SyncConnection, local: SyncIdentity, peer: SyncPeer) async throws -> SyncPeerChannel? {
        let context = try await Self.linkContext(connection)
        let key = try agreement()
        let first = try Self.prefix + Self.identity(local.id) + key.publicKey
        try await connection.send(first)
        guard let challenge = try await connection.receive(), challenge.count == Self.keySize * 2 else { return nil }
        let transcript = try first + Self.identity(peer.id) + challenge + context
        try await connection.send(CoreCrypto.signEd25519(privateKey: local.signingKey, message: Self.proof(transcript, initiator: true)))
        guard let signature = try await connection.receive(), signature.count == Self.signatureSize,
              CoreCrypto.verifyEd25519(publicKey: peer.signingKey, message: Self.proof(transcript, initiator: false), signature: signature)
        else { return nil }
        return Self.channel(key, remote: Data(challenge.prefix(Self.keySize)), transcript, peer.id, initiator: true)
    }

    func respond(
        _ connection: any SyncConnection, first: Data, local: SyncIdentity, peer: SyncPeer
    ) async throws -> SyncPeerChannel? {
        let first = Data(first)
        guard Self.claimedPeer(first) == peer.id else { return nil }
        let key = try agreement()
        let challenge = try key.publicKey + random(Self.keySize)
        let transcript = try await first + Self.identity(local.id) + challenge + Self.linkContext(connection)
        try await connection.send(challenge)
        guard let signature = try await connection.receive(), signature.count == Self.signatureSize,
              CoreCrypto.verifyEd25519(publicKey: peer.signingKey, message: Self.proof(transcript, initiator: true), signature: signature),
              let channel = Self.channel(key, remote: Data(first.suffix(Self.keySize)), transcript, peer.id, initiator: false)
        else { return nil }
        try await connection.send(CoreCrypto.signEd25519(privateKey: local.signingKey, message: Self.proof(transcript, initiator: false)))
        return channel
    }

    static func claimedPeer(_ frame: Data) -> String? {
        let first = Data(frame)
        guard first.count > prefix.count + 1 + keySize, first.prefix(prefix.count) == prefix else { return nil }
        let length = Int(first[prefix.count])
        guard first.count == prefix.count + 1 + length + keySize,
              let id = String(data: first.dropFirst(prefix.count + 1).prefix(length), encoding: .utf8),
              isValid(id)
        else { return nil }
        return id
    }

    private static func channel(
        _ key: CoreKeyPair, remote: Data, _ transcript: Data, _ peerId: String, initiator: Bool
    ) -> SyncPeerChannel? {
        guard var shared = try? CoreCrypto.agreeX25519(privateKey: key.privateKey, peerPublicKey: remote).withData({ Data($0) }),
              shared.count == keySize, shared.contains(where: { $0 != 0 })
        else { return nil }
        defer { shared.erase() }
        guard let hash = try? CoreCrypto.blake2b256(transcript),
              let secret = try? CoreCrypto.hkdfSHA256(secret: shared, salt: hash, info: metadataInfo, length: keySize)
        else { return nil }
        return SyncPeerChannel(key: secret, transcript: hash, peerId: peerId, initiator: initiator)
    }

    private static func linkContext(_ connection: any SyncConnection) async throws -> Data {
        guard let binding = try await connection.linkBinding() else { return Data() }
        guard binding.count == keySize else { throw SyncPeerError.invalidLinkBinding }
        return lanDomain + binding
    }

    private static func proof(_ transcript: Data, initiator: Bool) -> Data {
        proofDomain + Data([initiator ? 1 : 2]) + transcript
    }

    private static func identity(_ id: String) throws -> Data {
        guard isValid(id) else { throw SyncPeerError.invalidIdentifier }
        return Data([UInt8(id.utf8.count)]) + Data(id.utf8)
    }

    private static func isValid(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy {
            (0x61...0x7a).contains($0) || (0x41...0x5a).contains($0) || (0x30...0x39).contains($0) || $0 == 0x5f || $0 == 0x2d
        }
    }
}

actor SyncPeerChannel {
    private static let maximumMetadata = 4096

    nonisolated let peerId: String
    private var key: Data
    private let transcript: Data
    private let initiator: Bool
    private var used = false

    init(key: Data, transcript: Data, peerId: String, initiator: Bool) {
        self.key = key
        self.transcript = transcript
        self.peerId = peerId
        self.initiator = initiator
    }

    func exchangeAddresses(_ connection: any SyncConnection, local: Data) async throws -> Data? {
        guard !used else { throw SyncPeerError.channelUsed }
        used = true
        guard local.count <= Self.maximumMetadata else { return nil }
        try await connection.send(CoreCrypto.sealChaCha20Poly1305(
            key: key, nonce: Self.nonce(initiator), plaintext: local, associatedData: transcript
        ))
        guard let sealed = try await connection.receive(), (16...(Self.maximumMetadata + 16)).contains(sealed.count), !key.isEmpty
        else { return nil }
        return CoreCrypto.openChaCha20Poly1305(
            key: key, nonce: Self.nonce(!initiator), ciphertext: sealed, associatedData: transcript
        )
    }

    func close() {
        used = true
        key.erase()
    }

    private static func nonce(_ initiator: Bool) -> Data { Data([initiator ? 1 : 2]) + Data(count: 11) }
}
