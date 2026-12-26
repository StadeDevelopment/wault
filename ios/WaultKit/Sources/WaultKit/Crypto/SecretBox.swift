import Foundation
import StadeCrypto

enum SecretDomain: String {
    case deviceKeys = "wault.device.keys.v1"
    case deviceRoot = "wault.device.root.v1"
    case ratchetState = "wault.ratchet.state.v1"
}

struct SecretBox {
    let crypto: WaultCrypto

    func seal(_ plaintext: Data, dataKey: Data, generation: Int, domain: SecretDomain, label: String) throws -> Data {
        var key = try wrapKey(dataKey, domain, label)
        defer { key.erase() }
        let nonce = try crypto.randomBytes(Envelope.nonceLength)
        let ciphertext = try crypto.seal(plaintext, key: key, nonce: nonce, associatedData: associatedData(label, generation))
        return Envelope(generation: generation, nonce: nonce, ciphertext: ciphertext).encoded
    }

    func open(_ sealed: Data, dataKey: Data, domain: SecretDomain, label: String) -> Data? {
        guard let envelope = Envelope(sealed), var key = try? wrapKey(dataKey, domain, label) else { return nil }
        defer { key.erase() }
        return crypto.open(
            envelope.ciphertext,
            key: key,
            nonce: envelope.nonce,
            associatedData: associatedData(label, envelope.generation)
        )
    }

    private func wrapKey(_ dataKey: Data, _ domain: SecretDomain, _ label: String) throws -> Data {
        try crypto.hkdf(dataKey, salt: Data(label.utf8), info: Data(domain.rawValue.utf8), length: 32)
    }

    private func associatedData(_ label: String, _ generation: Int) -> Data {
        Data("\(label)|\(generation)".utf8)
    }
}
