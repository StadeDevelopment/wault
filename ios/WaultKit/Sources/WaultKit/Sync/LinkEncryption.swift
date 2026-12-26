import Foundation
import StadeCrypto

struct LinkEncryption {
    private static let magic = Data([0xfe, 0x01])
    private static let info = Data("wault-link-v1".utf8)
    private static let bindingInfo = Data("wault-link-v1.channel-binding.v1".utf8)

    let channelBinding: Data
    private let sendKey: Data
    private let receiveKey: Data
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0

    static func keyExchangeFrame(_ publicKey: Data) -> Data { magic + publicKey }

    static func peerKey(in frame: Data) -> Data? {
        frame.count == magic.count + 32 && frame.prefix(magic.count) == magic ? Data(frame.dropFirst(magic.count)) : nil
    }

    init?(own: CoreKeyPair, peer: Data) {
        guard own.publicKey != peer,
              var shared = try? CoreCrypto.agreeX25519(privateKey: own.privateKey, peerPublicKey: peer).withData({ Data($0) }),
              shared.count == 32, shared.contains(where: { $0 != 0 })
        else { return nil }
        defer { shared.erase() }
        let ownIsLower = own.publicKey.lexicographicallyPrecedes(peer)
        let salt = ownIsLower ? own.publicKey + peer : peer + own.publicKey
        guard var keys = try? CoreCrypto.hkdfSHA256(secret: shared, salt: salt, info: Self.info, length: 64),
              let binding = try? CoreCrypto.hkdfSHA256(secret: shared, salt: salt, info: Self.bindingInfo, length: 32)
        else { return nil }
        defer { keys.erase() }
        let lower = Data(keys.prefix(32)), upper = Data(keys.suffix(32))
        sendKey = ownIsLower ? lower : upper
        receiveKey = ownIsLower ? upper : lower
        channelBinding = binding
    }

    mutating func seal(_ plaintext: Data) throws -> Data {
        defer { sendCounter += 1 }
        return try CoreCrypto.sealChaCha20Poly1305(
            key: sendKey, nonce: Self.nonce(sendCounter), plaintext: plaintext, associatedData: Data()
        )
    }

    mutating func open(_ ciphertext: Data) -> Data? {
        defer { receiveCounter += 1 }
        return CoreCrypto.openChaCha20Poly1305(
            key: receiveKey, nonce: Self.nonce(receiveCounter), ciphertext: ciphertext, associatedData: Data()
        )
    }

    private static func nonce(_ counter: UInt64) -> Data {
        Data(count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) }
    }
}
