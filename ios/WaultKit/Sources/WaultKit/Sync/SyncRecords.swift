import Foundation

enum RecordKind: String, Codable {
    case item
    case folder
}

struct RecordDelta: Equatable {
    var kind: RecordKind
    var id: String
    var payload: Data
    var revision: Int64
    var createdAt: Int64
    var updatedAt: Int64
    var updatedBy: String
    var deleted: Bool

    static func == (left: Self, right: Self) -> Bool {
        left.kind == right.kind && left.id == right.id && left.revision == right.revision
            && left.updatedAt == right.updatedAt && left.updatedBy == right.updatedBy
            && left.deleted == right.deleted && left.payload == right.payload
    }
}

enum MergeDecision {
    case takeIncoming
    case keepLocal
    case identical
}

enum MergeEngine {
    static func decide(_ local: RecordDelta?, _ incoming: RecordDelta) -> MergeDecision {
        guard let local else { return .takeIncoming }
        if local == incoming { return .identical }
        if incoming.revision != local.revision { return incoming.revision > local.revision ? .takeIncoming : .keepLocal }
        if incoming.updatedAt != local.updatedAt { return incoming.updatedAt > local.updatedAt ? .takeIncoming : .keepLocal }
        if incoming.deleted != local.deleted { return incoming.deleted ? .takeIncoming : .keepLocal }
        if KotlinText.precedes(local.updatedBy, incoming.updatedBy) { return .takeIncoming }
        return KotlinText.precedes(incoming.updatedBy, local.updatedBy) ? .keepLocal : .identical
    }
}

enum SyncMessage: Equatable {
    case offer(envelopeId: String, sinceUpdatedAt: Int64, sentAt: Int64)
    case push(envelopeId: String, deltas: [RecordDelta], highWaterMark: Int64, sentAt: Int64, generation: Int)
    case rekey(envelopeId: String, generation: Int, dataKey: Data)
    case rekeyAck(generation: Int)
    case rekeyRequest(currentGeneration: Int)
    case ack(envelopeId: String, acknowledgedUpTo: Int64)
    case revoke(envelopeId: String, revokedDeviceId: String, rotatedAt: Int64)

    var encoded: Data { json.encoded }

    init(decoding data: Data) throws {
        self = try JSONDecoder().decode(SyncMessage.self, from: data)
    }
}

extension OrderedJSON {
    static func signedBytes(_ data: Data) -> OrderedJSON {
        .array(data.map { .integer(Int64(Int8(bitPattern: $0))) })
    }
}

private extension KeyedDecodingContainer {
    func signedBytes(_ key: Key) throws -> Data {
        Data(try decode([Int8].self, forKey: key).map(UInt8.init(bitPattern:)))
    }

    func integer(_ key: Key) throws -> Int { Int(try decode(Int32.self, forKey: key)) }
}

extension RecordDelta: Decodable {
    private enum Keys: String, CodingKey { case kind, id, payload, revision, createdAt, updatedAt, updatedBy, deleted }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        kind = try values.decode(RecordKind.self, forKey: .kind)
        id = try values.decode(String.self, forKey: .id)
        payload = try values.signedBytes(.payload)
        revision = try values.decode(Int64.self, forKey: .revision)
        createdAt = try values.decode(Int64.self, forKey: .createdAt)
        updatedAt = try values.decode(Int64.self, forKey: .updatedAt)
        updatedBy = try values.decode(String.self, forKey: .updatedBy)
        deleted = try values.decode(Bool.self, forKey: .deleted)
    }

    var json: OrderedJSON {
        .object([
            ("kind", .string(kind.rawValue)),
            ("id", .string(id)),
            ("payload", .signedBytes(payload)),
            ("revision", .integer(revision)),
            ("createdAt", .integer(createdAt)),
            ("updatedAt", .integer(updatedAt)),
            ("updatedBy", .string(updatedBy)),
            ("deleted", .boolean(deleted))
        ])
    }
}

extension SyncMessage: Decodable {
    private enum Kind: String, Decodable { case offer, push, rekey, rekeyAck, rekeyRequest, ack, revoke }

    private enum Keys: String, CodingKey {
        case kind, envelopeId, sinceUpdatedAt, sentAt, deltas, highWaterMark, generation, dataKey
        case currentGeneration, acknowledgedUpTo, revokedDeviceId, rotatedAt
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        func text(_ key: Keys) throws -> String { try values.decode(String.self, forKey: key) }
        func long(_ key: Keys) throws -> Int64 { try values.decode(Int64.self, forKey: key) }
        self = switch try values.decode(Kind.self, forKey: .kind) {
        case .offer:
            .offer(envelopeId: try text(.envelopeId), sinceUpdatedAt: try long(.sinceUpdatedAt), sentAt: try long(.sentAt))
        case .push:
            .push(
                envelopeId: try text(.envelopeId), deltas: try values.decode([RecordDelta].self, forKey: .deltas),
                highWaterMark: try long(.highWaterMark), sentAt: try long(.sentAt), generation: try values.number(.generation, default: 0)
            )
        case .rekey:
            .rekey(envelopeId: try text(.envelopeId), generation: try values.integer(.generation), dataKey: try values.signedBytes(.dataKey))
        case .rekeyAck: .rekeyAck(generation: try values.integer(.generation))
        case .rekeyRequest: .rekeyRequest(currentGeneration: try values.integer(.currentGeneration))
        case .ack: .ack(envelopeId: try text(.envelopeId), acknowledgedUpTo: try long(.acknowledgedUpTo))
        case .revoke:
            .revoke(envelopeId: try text(.envelopeId), revokedDeviceId: try text(.revokedDeviceId), rotatedAt: try long(.rotatedAt))
        }
    }

    private var json: OrderedJSON {
        func tagged(_ kind: Kind, _ members: [(String, OrderedJSON)]) -> OrderedJSON {
            .object([("kind", .string(kind.rawValue))] + members)
        }
        switch self {
        case .offer(let envelopeId, let since, let sentAt):
            return tagged(.offer, [("envelopeId", .string(envelopeId)), ("sinceUpdatedAt", .integer(since)), ("sentAt", .integer(sentAt))])
        case .push(let envelopeId, let deltas, let mark, let sentAt, let generation):
            return tagged(.push, [
                ("envelopeId", .string(envelopeId)), ("deltas", .array(deltas.map(\.json))),
                ("highWaterMark", .integer(mark)), ("sentAt", .integer(sentAt))
            ] + (generation == 0 ? [] : [("generation", .number(generation))]))
        case .rekey(let envelopeId, let generation, let dataKey):
            return tagged(.rekey, [
                ("envelopeId", .string(envelopeId)), ("generation", .number(generation)), ("dataKey", .signedBytes(dataKey))
            ])
        case .rekeyAck(let generation): return tagged(.rekeyAck, [("generation", .number(generation))])
        case .rekeyRequest(let generation): return tagged(.rekeyRequest, [("currentGeneration", .number(generation))])
        case .ack(let envelopeId, let upTo):
            return tagged(.ack, [("envelopeId", .string(envelopeId)), ("acknowledgedUpTo", .integer(upTo))])
        case .revoke(let envelopeId, let device, let rotatedAt):
            return tagged(.revoke, [
                ("envelopeId", .string(envelopeId)), ("revokedDeviceId", .string(device)), ("rotatedAt", .integer(rotatedAt))
            ])
        }
    }
}
