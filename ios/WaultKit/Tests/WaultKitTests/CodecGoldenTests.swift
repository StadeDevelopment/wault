import Foundation
import StadeCrypto
import Testing
@testable import WaultKit

@Suite("Formats written by the Kotlin product")
struct CodecGoldenTests {
    struct Codec: Decodable {
        struct Record: Decodable {
            let id: String
            let revision: Int64
            let generation: Int
            let folderId: String?
            let favorite: Bool
            let plaintext: String
            let sealed: String
        }

        struct Folder: Decodable {
            let name: String
            let icon: String
            let encoded: String
            let decodedName: String
            let decodedIcon: String
        }

        struct Box: Decodable {
            let domain: String
            let label: String
            let plaintext: String
            let generation: Int
            let sealed: String
        }

        let dataKey: String
        let seed: String
        let records: [Record]
        let folders: [Folder]
        let boxes: [Box]
    }

    struct Crypto: Decodable {
        struct Argon: Decodable {
            let memoryKib: Int
            let iterations: Int
            let parallelism: Int
            let password: String
            let salt: String
            let output: String
        }

        struct Hkdf: Decodable {
            let secret: String
            let salt: String
            let info: String
            let length: Int
            let output: String
        }

        struct Aead: Decodable {
            let key: String
            let nonce: String
            let aad: String
            let plaintext: String
            let ciphertext: String
        }

        struct Hash: Decodable {
            let input: String
            let output: String
        }

        let hash: [Hash]
        let hkdf: [Hkdf]
        let argon2id: [Argon]
        let aead: [Aead]
        let deterministic: [String]
    }

    @Test func primitivesMatch() throws {
        let golden = try Golden.load("crypto", as: Crypto.self)
        let crypto = WaultCrypto()
        for vector in golden.hash {
            #expect(try crypto.hash(Data(hex: vector.input)).hexadecimal == vector.output)
        }
        for vector in golden.hkdf {
            let output = try crypto.hkdf(
                Data(hex: vector.secret), salt: Data(hex: vector.salt), info: Data(vector.info.utf8), length: vector.length
            )
            #expect(output.hexadecimal == vector.output)
        }
        for vector in golden.argon2id {
            let output = try CoreCrypto.argon2id(
                password: Data(vector.password.utf8),
                salt: Data(hex: vector.salt),
                parameters: Argon2Parameters(
                    memoryKib: vector.memoryKib, iterations: vector.iterations, parallelism: vector.parallelism
                )
            )
            #expect(try output.withData { $0.hexadecimal } == vector.output)
        }
        for vector in golden.aead {
            let key = Data(hex: vector.key), nonce = Data(hex: vector.nonce), aad = Data(hex: vector.aad)
            #expect(try crypto.seal(Data(hex: vector.plaintext), key: key, nonce: nonce, associatedData: aad).hexadecimal == vector.ciphertext)
            #expect(crypto.open(Data(hex: vector.ciphertext), key: key, nonce: nonce, associatedData: aad)?.hexadecimal == vector.plaintext)
        }
        let random = DeterministicRandom("golden")
        #expect(try [1, 40, 3, 64].map { try random.next($0).hexadecimal } == golden.deterministic)
    }

    @Test func recordsOpenAndSealToTheSameBytes() throws {
        let golden = try Golden.load("codec", as: Codec.self)
        let dataKey = Data(hex: golden.dataKey)
        let crypto = DeterministicRandom.crypto(golden.seed)
        let codec = ItemCodec(crypto: crypto)
        #expect(golden.records.count == 8)
        for record in golden.records {
            let sealed = SealedRecord(id: record.id, revision: record.revision, payload: Data(hex: record.sealed))
            let body = try codec.openItem(sealed, dataKey: dataKey)
            #expect(String(decoding: body.json.encoded, as: UTF8.self) == record.plaintext)
            #expect(body.folderId == record.folderId)
            #expect(body.favorite == record.favorite)
            let item = VaultItem(
                id: record.id, content: body.content, folderId: body.folderId, favorite: body.favorite,
                createdAt: 1, updatedAt: 2, revision: record.revision, updatedBy: "device-a"
            )
            #expect(try codec.sealItem(item, dataKey: dataKey, generation: record.generation).hexadecimal == record.sealed)
        }
    }

    @Test func aRecordIsBoundToItsIdRevisionAndGeneration() throws {
        let golden = try Golden.load("codec", as: Codec.self)
        let record = golden.records[0]
        let dataKey = Data(hex: golden.dataKey)
        let codec = ItemCodec(crypto: WaultCrypto())
        let payload = Data(hex: record.sealed)
        var otherGeneration = payload
        otherGeneration[4] ^= 1
        let forgeries = [
            SealedRecord(id: record.id + "x", revision: record.revision, payload: payload),
            SealedRecord(id: record.id, revision: record.revision + 1, payload: payload),
            SealedRecord(id: record.id, revision: record.revision, payload: otherGeneration),
            SealedRecord(id: record.id, revision: record.revision, payload: payload.dropLast()),
            SealedRecord(id: record.id, revision: record.revision, payload: Data(payload.prefix(17)))
        ]
        for forgery in forgeries {
            #expect(throws: ItemCodecFailure.cannotOpen(forgery.id)) { try codec.openItem(forgery, dataKey: dataKey) }
        }
        #expect(throws: ItemCodecFailure.self) {
            try codec.openFolder(SealedRecord(id: record.id, revision: record.revision, payload: payload), dataKey: dataKey)
        }
    }

    @Test func folderPayloadsMatch() throws {
        for folder in try Golden.load("codec", as: Codec.self).folders {
            #expect(FolderPayload.encode(name: folder.name, icon: folder.icon) == folder.encoded)
            let decoded = FolderPayload.decode(folder.encoded)
            #expect(decoded.name == folder.decodedName)
            #expect(decoded.icon == folder.decodedIcon)
        }
    }

    @Test func secretBoxesOpenAndSealToTheSameBytes() throws {
        let golden = try Golden.load("codec", as: Codec.self)
        let dataKey = Data(hex: golden.dataKey)
        for box in golden.boxes {
            let domain = try #require(SecretDomain(rawValue: box.domain))
            let sealed = Data(hex: box.sealed)
            let opened = SecretBox(crypto: WaultCrypto()).open(sealed, dataKey: dataKey, domain: domain, label: box.label)
            #expect(opened?.hexadecimal == box.plaintext)
            let nonce = try #require(Envelope(sealed)).nonce
            let replay = SecretBox(crypto: WaultCrypto { _ in nonce })
            #expect(try replay.seal(
                Data(hex: box.plaintext), dataKey: dataKey, generation: box.generation, domain: domain, label: box.label
            ) == sealed)
        }
    }
}
