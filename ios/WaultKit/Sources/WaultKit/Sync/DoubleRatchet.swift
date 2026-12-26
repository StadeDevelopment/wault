import Foundation
import StadeCrypto

struct RatchetState: Codable, Equatable {
    var rootKey: Data
    var sendChainKey: Data?
    var recvChainKey: Data?
    var dhSendPriv: Data
    var dhSendPub: Data
    var dhRecvPub: Data?
    var mlkemSendPriv = Data()
    var mlkemSendPub = Data()
    var mlkemRecvPub: Data?
    var pendingKemCiphertext: Data?
    var sendCounter = 0
    var recvCounter = 0
    var previousSendCounter = 0
    var skipped = SkippedKeys()

    var encoded: Data {
        func bytes(_ data: Data) -> OrderedJSON { .string(data.base64EncodedString()) }
        func optional(_ data: Data?) -> OrderedJSON { data.map(bytes) ?? .null }
        return OrderedJSON.object([
            ("rootKey", bytes(rootKey)),
            ("sendChainKey", optional(sendChainKey)),
            ("recvChainKey", optional(recvChainKey)),
            ("dhSendPriv", bytes(dhSendPriv)),
            ("dhSendPub", bytes(dhSendPub)),
            ("dhRecvPub", optional(dhRecvPub)),
            ("mlkemSendPriv", bytes(mlkemSendPriv)),
            ("mlkemSendPub", bytes(mlkemSendPub)),
            ("mlkemRecvPub", optional(mlkemRecvPub)),
            ("pendingKemCiphertext", optional(pendingKemCiphertext)),
            ("sendCounter", .number(sendCounter)),
            ("recvCounter", .number(recvCounter)),
            ("previousSendCounter", .number(previousSendCounter)),
            ("skipped", .object(skipped.order.compactMap { key in skipped.keys[key].map { (key, bytes($0)) } }))
        ]).encoded
    }
}

struct SkippedKeys: Codable, Equatable {
    private(set) var order: [String] = []
    private(set) var keys: [String: Data] = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        keys = try decoder.singleValueContainer().decode([String: Data].self)
        order = keys.keys.sorted()
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(keys)
    }

    mutating func insert(_ key: Data, for name: String, limit: Int) {
        if keys.updateValue(key, forKey: name) == nil { order.append(name) }
        while order.count > limit { keys.removeValue(forKey: order.removeFirst()) }
    }

    mutating func remove(_ name: String) -> Data? {
        guard let key = keys.removeValue(forKey: name) else { return nil }
        order.removeAll { $0 == name }
        return key
    }
}

struct DoubleRatchet {
    private struct Header {
        static let kemPublicLength = 1184
        static let kemCiphertextLength = 1088

        let encoded: Data
        let dhPublic: Data
        let previousCounter: Int
        let counter: Int
        var kemPublic: Data?
        var kemCiphertext: Data?

        init(dhPublic: Data, previousCounter: Int, counter: Int, kemPublic: Data?, kemCiphertext: Data?) {
            self.dhPublic = dhPublic
            self.previousCounter = previousCounter
            self.counter = counter
            self.kemPublic = kemPublic
            self.kemCiphertext = kemCiphertext
            let flags = UInt8(kemPublic == nil ? 0 : 1) | UInt8(kemCiphertext == nil ? 0 : 2)
            encoded = Data([0, 1, flags]) + DoubleRatchet.bigEndian(previousCounter) + DoubleRatchet.bigEndian(counter)
                + dhPublic + (kemPublic ?? Data()) + (kemCiphertext ?? Data())
        }

        init?(_ data: Data) {
            encoded = Data(data)
            guard encoded.count >= 43, encoded[0] == 0, encoded[1] == 1 else { return nil }
            previousCounter = DoubleRatchet.integer(encoded[3..<7])
            counter = DoubleRatchet.integer(encoded[7..<11])
            dhPublic = Data(encoded[11..<43])
            var rest = encoded.dropFirst(43)
            func take(_ count: Int) -> Data? {
                guard rest.count >= count else { return nil }
                defer { rest = rest.dropFirst(count) }
                return Data(rest.prefix(count))
            }
            if encoded[2] & 1 != 0 {
                guard let value = take(Self.kemPublicLength) else { return nil }
                kemPublic = value
            }
            if encoded[2] & 2 != 0 {
                guard let value = take(Self.kemCiphertextLength) else { return nil }
                kemCiphertext = value
            }
        }
    }

    private static let maximumSkipPerStep = 1000
    private static let maximumSkippedStored = 2000
    private static let stepInfo = Data("wault-pqdr-step-v1".utf8)
    private static let chainInfo = Data("wault-dr-chain".utf8)
    private static let nonceInfo = Data("wault-dr-nonce".utf8)
    private static let keyInfo = Data("wault-dr-key".utf8)

    static func start(
        rootSeed: Data, own: CoreKeyPair, peerPublic: Data, initiator: Bool, ownKem: CoreKeyPair? = nil, peerKemPublic: Data? = nil
    ) throws -> RatchetState {
        let outgoing = try derive(rootSeed, Data("wault-dr-a2b".utf8), 32)
        let incoming = try derive(rootSeed, Data("wault-dr-b2a".utf8), 32)
        var state = RatchetState(
            rootKey: rootSeed,
            sendChainKey: initiator ? outgoing : incoming,
            recvChainKey: initiator ? incoming : outgoing,
            dhSendPriv: try own.privateKey.withData { Data($0) },
            dhSendPub: own.publicKey,
            dhRecvPub: peerPublic
        )
        state.mlkemSendPriv = try ownKem?.privateKey.withData { Data($0) } ?? Data()
        state.mlkemSendPub = ownKem?.publicKey ?? Data()
        state.mlkemRecvPub = peerKemPublic
        if initiator { try sendStep(&state, peerPublic) }
        return state
    }

    static func encrypt(_ state: inout RatchetState, _ plaintext: Data, associatedData: Data) throws -> Data {
        guard let chain = state.sendChainKey else { throw VaultFailure.locked }
        let (next, messageKey) = try advance(chain)
        let header = Header(
            dhPublic: state.dhSendPub, previousCounter: state.previousSendCounter, counter: state.sendCounter,
            kemPublic: state.mlkemSendPub.isEmpty ? nil : state.mlkemSendPub, kemCiphertext: state.pendingKemCiphertext
        )
        let ciphertext = try CoreCrypto.sealChaCha20Poly1305(
            key: derive(messageKey, keyInfo, 32), nonce: derive(messageKey, nonceInfo, 12),
            plaintext: plaintext, associatedData: associatedData + header.encoded
        )
        state.sendChainKey = next
        state.sendCounter += 1
        return bigEndian(header.encoded.count) + header.encoded + ciphertext
    }

    static func decrypt(_ state: inout RatchetState, _ frame: Data, associatedData: Data, requirePostQuantum: Bool = false) -> Data? {
        let frame = Data(frame)
        guard frame.count >= 4 else { return nil }
        let length = integer(frame.prefix(4))
        guard length >= 43, length <= frame.count - 4, let header = Header(frame[4..<(4 + length)]) else { return nil }
        let ciphertext = Data(frame[(4 + length)...])
        let context = associatedData + header.encoded
        var candidate = state

        if let key = candidate.skipped.remove(name(header.dhPublic, header.counter)) {
            guard let plaintext = open(key, ciphertext, context) else { return nil }
            state = candidate
            return plaintext
        }
        if header.dhPublic == state.dhSendPub { return nil }
        let startsStep = state.dhRecvPub != header.dhPublic
        if !startsStep, header.counter < state.recvCounter { return nil }
        if requirePostQuantum, startsStep, header.kemCiphertext == nil || header.kemPublic == nil { return nil }

        do {
            var kemSecret = Data()
            if let ciphertext = header.kemCiphertext {
                guard !state.mlkemSendPriv.isEmpty else { return nil }
                kemSecret = try CoreCrypto.decapsulateMLKEM768(privateKey: SecretBytes(copying: state.mlkemSendPriv), ciphertext: ciphertext)
                    .withData { Data($0) }
            }
            if startsStep {
                try skip(&candidate, until: header.previousCounter)
                try receiveStep(&candidate, header, kemSecret)
            }
            try skip(&candidate, until: header.counter)
            guard let chain = candidate.recvChainKey else { return nil }
            let (next, messageKey) = try advance(chain)
            candidate.recvChainKey = next
            candidate.recvCounter += 1
            guard let plaintext = open(messageKey, ciphertext, context) else { return nil }
            state = candidate
            return plaintext
        } catch {
            return nil
        }
    }

    private static func receiveStep(_ state: inout RatchetState, _ header: Header, _ kemSecret: Data) throws {
        state.recvCounter = 0
        state.dhRecvPub = header.dhPublic
        if let kemPublic = header.kemPublic { state.mlkemRecvPub = kemPublic }
        let shared = try CoreCrypto.agreeX25519(privateKey: SecretBytes(copying: state.dhSendPriv), peerPublicKey: header.dhPublic).withData { Data($0) }
        let derived = try CoreCrypto.hkdfSHA256(secret: shared + kemSecret, salt: state.rootKey, info: stepInfo, length: 64)
        state.rootKey = Data(derived.prefix(32))
        state.recvChainKey = Data(derived.suffix(32))
        try sendStep(&state, header.dhPublic)
    }

    private static func sendStep(_ state: inout RatchetState, _ peerPublic: Data) throws {
        let agreement = try CoreCrypto.generateX25519()
        let kem = try CoreCrypto.generateMLKEM768()
        let encapsulation = try state.mlkemRecvPub.map { try CoreCrypto.encapsulateMLKEM768(peerPublicKey: $0) }
        let shared = try CoreCrypto.agreeX25519(privateKey: agreement.privateKey, peerPublicKey: peerPublic)
            .withData { Data($0) }
        let kemSecret = try encapsulation?.sharedSecret.withData { Data($0) } ?? Data()
        let derived = try CoreCrypto.hkdfSHA256(secret: shared + kemSecret, salt: state.rootKey, info: stepInfo, length: 64)
        state.dhSendPriv = try agreement.privateKey.withData { Data($0) }
        state.dhSendPub = agreement.publicKey
        state.mlkemSendPriv = try kem.privateKey.withData { Data($0) }
        state.mlkemSendPub = kem.publicKey
        state.pendingKemCiphertext = encapsulation?.ciphertext
        state.rootKey = Data(derived.prefix(32))
        state.sendChainKey = Data(derived.suffix(32))
        state.previousSendCounter = state.sendCounter
        state.sendCounter = 0
    }

    private static func skip(_ state: inout RatchetState, until target: Int) throws {
        guard var chain = state.recvChainKey, let peer = state.dhRecvPub else { return }
        let limit = min(target, state.recvCounter + maximumSkipPerStep)
        while state.recvCounter < limit {
            let (next, key) = try advance(chain)
            state.skipped.insert(key, for: name(peer, state.recvCounter), limit: maximumSkippedStored)
            chain = next
            state.recvCounter += 1
        }
        state.recvChainKey = chain
    }

    private static func advance(_ chain: Data) throws -> (Data, Data) {
        let derived = try derive(chain, chainInfo, 64)
        return (Data(derived.prefix(32)), Data(derived.suffix(32)))
    }

    private static func open(_ messageKey: Data, _ ciphertext: Data, _ associatedData: Data) -> Data? {
        guard let key = try? derive(messageKey, keyInfo, 32), let nonce = try? derive(messageKey, nonceInfo, 12) else { return nil }
        return CoreCrypto.openChaCha20Poly1305(key: key, nonce: nonce, ciphertext: ciphertext, associatedData: associatedData)
    }

    private static func derive(_ secret: Data, _ info: Data, _ length: Int) throws -> Data {
        try CoreCrypto.hkdfSHA256(secret: secret, salt: Data(), info: info, length: length)
    }

    private static func name(_ dhPublic: Data, _ counter: Int) -> String { "\(dhPublic.hexadecimal):\(counter)" }

    fileprivate static func bigEndian(_ value: Int) -> Data {
        withUnsafeBytes(of: Int32(truncatingIfNeeded: value).bigEndian) { Data($0) }
    }

    fileprivate static func integer(_ bytes: Data) -> Int {
        Int(Int32(bitPattern: bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }))
    }
}
