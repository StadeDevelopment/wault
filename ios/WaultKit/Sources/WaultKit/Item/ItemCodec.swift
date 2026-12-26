import Foundation
import StadeCrypto

struct SealedRecord: Equatable {
    let id: String
    let revision: Int64
    let payload: Data
}

enum ItemCodecFailure: Error, Equatable {
    case cannotOpen(String)
}

struct ItemCodec {
    private enum Domain: String {
        case item = "wault.item.v1"
        case folder = "wault.folder.v1"
    }

    let crypto: WaultCrypto

    func sealItem(_ item: VaultItem, dataKey: Data, generation: Int) throws -> Data {
        var plaintext = ItemBody(content: item.content, folderId: item.folderId, favorite: item.favorite).json.encoded
        defer { plaintext.erase() }
        return try seal(plaintext, .item, id: item.id, revision: item.revision, dataKey: dataKey, generation: generation)
    }

    func openItem(_ record: SealedRecord, dataKey: Data) throws -> ItemBody {
        var plaintext = try open(record, .item, dataKey: dataKey)
        defer { plaintext.erase() }
        do {
            return try JSONDecoder().decode(ItemBody.self, from: plaintext)
        } catch {
            throw ItemCodecFailure.cannotOpen(record.id)
        }
    }

    func sealFolder(_ payload: String, id: String, revision: Int64, dataKey: Data, generation: Int) throws -> Data {
        try seal(Data(payload.utf8), .folder, id: id, revision: revision, dataKey: dataKey, generation: generation)
    }

    func openFolder(_ record: SealedRecord, dataKey: Data) throws -> String {
        String(decoding: try open(record, .folder, dataKey: dataKey), as: UTF8.self)
    }

    func generation(of payload: Data) -> Int? {
        Envelope(payload)?.generation
    }

    private func seal(
        _ plaintext: Data,
        _ domain: Domain,
        id: String,
        revision: Int64,
        dataKey: Data,
        generation: Int
    ) throws -> Data {
        var key = try recordKey(dataKey, domain, id)
        defer { key.erase() }
        let nonce = try crypto.randomBytes(Envelope.nonceLength)
        let ciphertext = try crypto.seal(
            plaintext,
            key: key,
            nonce: nonce,
            associatedData: associatedData(id, revision, generation)
        )
        return Envelope(generation: generation, nonce: nonce, ciphertext: ciphertext).encoded
    }

    private func open(_ record: SealedRecord, _ domain: Domain, dataKey: Data) throws -> Data {
        guard let envelope = Envelope(record.payload) else { throw ItemCodecFailure.cannotOpen(record.id) }
        var key = try recordKey(dataKey, domain, record.id)
        defer { key.erase() }
        guard let plaintext = crypto.open(
            envelope.ciphertext,
            key: key,
            nonce: envelope.nonce,
            associatedData: associatedData(record.id, record.revision, envelope.generation)
        ) else { throw ItemCodecFailure.cannotOpen(record.id) }
        return plaintext
    }

    private func recordKey(_ dataKey: Data, _ domain: Domain, _ id: String) throws -> Data {
        try crypto.hkdf(dataKey, salt: Data(id.utf8), info: Data(domain.rawValue.utf8), length: 32)
    }

    private func associatedData(_ id: String, _ revision: Int64, _ generation: Int) -> Data {
        Data("\(id)|\(revision)|\(generation)".utf8)
    }
}
