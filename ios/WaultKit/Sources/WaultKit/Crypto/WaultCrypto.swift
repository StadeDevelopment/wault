import Foundation
import StadeCrypto

public struct WaultCrypto: Sendable {
    public typealias RandomSource = @Sendable (Int) throws -> Data

    private let random: RandomSource

    public init(random: @escaping RandomSource = { try CoreCrypto.randomBytes($0) }) {
        self.random = random
    }

    func randomBytes(_ count: Int) throws -> Data {
        try random(count)
    }

    func randomIdentifier() throws -> String {
        try randomBytes(16).hexadecimal
    }

    func hash(_ data: Data) throws -> Data {
        try CoreCrypto.blake2b256(data)
    }

    func hkdf(_ secret: Data, salt: Data, info: Data, length: Int) throws -> Data {
        try CoreCrypto.hkdfSHA256(secret: secret, salt: salt, info: info, length: length)
    }

    func seal(_ plaintext: Data, key: Data, nonce: Data, associatedData: Data = Data()) throws -> Data {
        try CoreCrypto.sealChaCha20Poly1305(key: key, nonce: nonce, plaintext: plaintext, associatedData: associatedData)
    }

    func open(_ ciphertext: Data, key: Data, nonce: Data, associatedData: Data = Data()) -> Data? {
        CoreCrypto.openChaCha20Poly1305(key: key, nonce: nonce, ciphertext: ciphertext, associatedData: associatedData)
    }
}
