import Foundation
import StadeCrypto
import StadeTor

private struct PendingPush {
    let envelopeId: String
    let since: Int64
    let highWaterMark: Int64
    let known: Set<RecordVersion>
}

final class ExchangeTurn {
    let link: any SyncConnection
    let dialed: Bool
    var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ link: any SyncConnection, dialed: Bool) {
        self.link = link
        self.dialed = dialed
    }
}

private struct RecordVersion: Hashable {
    let kind: RecordKind
    let id: String
    let revision: Int64
    let updatedAt: Int64
    let updatedBy: String
    let deleted: Bool

    init(_ delta: RecordDelta) {
        kind = delta.kind
        id = delta.id
        revision = delta.revision
        updatedAt = delta.updatedAt
        updatedBy = delta.updatedBy
        deleted = delta.deleted
    }
}

public enum DeviceRevocation: Equatable, Sendable {
    case revoked
    case needsMasterPassword
    case incomplete
}

extension VaultSession {
    private static let handshakeSeconds = 20.0
    private static let exchangeSeconds = 60.0
    private static let onionInfo = Data("WAULT/IOS/ONION/1".utf8)

    public func pairedDevices() throws -> [PairedDevice] {
        guard isUnlocked else { throw VaultFailure.locked }
        return try peers.pairedDevices()
    }

    func onionServiceKey() throws -> OnionServiceKey {
        guard isUnlocked else { throw VaultFailure.locked }
        let local = try device.device()
        var seed = try local.signing.privateKey.withData {
            try CoreCrypto.hkdfBLAKE2b256(secret: $0, salt: Data(local.id.utf8), info: Self.onionInfo, length: 32)
        }
        return try OnionServiceKey(seed: SecretBytes(consuming: &seed))
    }

    public func setAddress(_ address: LanAddress, of deviceId: String) throws {
        guard isUnlocked else { throw VaultFailure.locked }
        try peers.setAddresses(deviceId, lan: address.text, onion: nil)
    }

    public func revokeDevice(_ id: String) throws -> DeviceRevocation {
        guard isUnlocked else { throw VaultFailure.locked }
        guard vault.canRotate else { return .needsMasterPassword }
        try peers.revoke(id)
        return try rotateDataKey() ? .revoked : .incomplete
    }

    func synchronize(
        _ link: any SyncConnection, peer expected: String? = nil, first: Data? = nil, addresses: [LanAddress], onion: String? = nil
    ) async -> Bool {
        do {
            return try await exchange(link, expected, first, addresses.map(\.text) + [onion].compactMap(\.self))
        } catch {
            return false
        }
    }

    private func exchange(
        _ link: any SyncConnection, _ expected: String?, _ first: Data?, _ addresses: [String]
    ) async throws -> Bool {
        guard isUnlocked, let peerId = expected ?? first.flatMap(SyncPeerAuth.claimedPeer), let peer = try peers.peer(peerId)
        else { return false }
        let local = try device.device()
        let own = SyncIdentity(id: local.id, signingKey: local.signing.privateKey)
        let remote = SyncPeer(id: peer.id, signingKey: peer.signingKey)
        let handshake = link.closing(after: Self.handshakeSeconds)
        defer { handshake.cancel() }
        let authenticated = if let first {
            try await SyncPeerAuth().respond(link, first: first, local: own, peer: remote)
        } else {
            try await SyncPeerAuth().initiate(link, local: own, peer: remote)
        }
        guard let channel = authenticated else { return false }
        let advertised = try await channel.exchangeAddresses(link, local: Data(addresses.joined(separator: ",").utf8))
        await channel.close()
        handshake.cancel()
        guard let advertised else { return false }

        let deadline = link.closing(after: Self.exchangeSeconds)
        defer { deadline.cancel() }
        let completed: Bool
        if first == nil {
            guard turns[peerId] == nil else { return false }
            let turn = beginTurn(link, peerId, dialed: true)
            defer { endTurn(turn, peerId) }
            completed = try await initiate(link, peerId)
        } else {
            guard let opening = try await link.receive() else { return false }
            while let holder = turns[peerId] {
                if holder.dialed, local.id > peerId { await holder.link.close() }
                guard turns[peerId] === holder else { continue }
                await withCheckedContinuation { holder.waiting.append($0) }
            }
            let turn = beginTurn(link, peerId, dialed: false)
            defer { endTurn(turn, peerId) }
            completed = try await respond(link, peerId, opening)
        }
        if completed { try remember(advertised, from: peerId, dialed: first == nil, remoteHost: await link.remoteHost) }
        return completed
    }

    private func beginTurn(_ link: any SyncConnection, _ peerId: String, dialed: Bool) -> ExchangeTurn {
        let turn = ExchangeTurn(link, dialed: dialed)
        turns[peerId] = turn
        return turn
    }

    private func endTurn(_ turn: ExchangeTurn, _ peerId: String) {
        turns[peerId] = nil
        turn.waiting.forEach { $0.resume() }
    }

    private func initiate(_ link: any SyncConnection, _ peerId: String) async throws -> Bool {
        guard let peer = try peers.peer(peerId) else { return false }
        let generation = vault.keyGeneration
        if peer.keyGeneration < generation {
            var dataKey = try vault.withDataKey { Data($0) }
            defer { dataKey.erase() }
            try await send(.rekey(envelopeId: crypto.randomIdentifier(), generation: generation, dataKey: dataKey), link, peerId)
            guard case .rekeyAck(generation) = try await receive(link, peerId) else { return false }
            try peers.setKeyGeneration(generation, of: peerId)
        }
        let (push, pending) = try preparePush(for: peerId, generation: generation)
        try await send(push, link, peerId)
        switch try await receive(link, peerId) {
        case .push(let envelopeId, let deltas, let mark, _, let theirs):
            guard theirs == generation, vault.keyGeneration == generation else {
                try peers.setKeyGeneration(theirs, of: peerId)
                return false
            }
            try absorb(deltas, envelopeId: envelopeId, highWaterMark: mark, from: peerId)
            try await send(.ack(envelopeId: envelopeId, acknowledgedUpTo: mark), link, peerId)
            try finish(pending, applied: deltas, with: peerId)
            return true
        case .rekeyRequest(let current):
            try peers.setKeyGeneration(current, of: peerId)
            return false
        default: return false
        }
    }

    private func respond(_ link: any SyncConnection, _ peerId: String, _ opening: Data) async throws -> Bool {
        guard var incoming = try open(opening, from: peerId) else { return false }
        if case .rekey(_, let generation, var dataKey) = incoming {
            defer { dataKey.erase() }
            guard try accept(dataKey, generation: generation) else { return false }
            try await send(.rekeyAck(generation: generation), link, peerId)
            guard let next = try await receive(link, peerId) else { return false }
            incoming = next
        }
        guard case .push(let envelopeId, let deltas, let mark, _, let theirs) = incoming else { return false }
        let generation = vault.keyGeneration
        guard theirs == generation else {
            try await send(.rekeyRequest(currentGeneration: generation), link, peerId)
            return false
        }
        try absorb(deltas, envelopeId: envelopeId, highWaterMark: mark, from: peerId)
        let (push, pending) = try preparePush(for: peerId, generation: generation)
        try await send(push, link, peerId)
        guard case .ack(pending.envelopeId, _) = try await receive(link, peerId) else { return false }
        try finish(pending, applied: deltas, with: peerId)
        try peers.setKeyGeneration(generation, of: peerId)
        return true
    }

    private func accept(_ dataKey: Data, generation: Int) throws -> Bool {
        if generation == vault.keyGeneration {
            guard try vault.withDataKey({ ConstantTime.equals($0, dataKey) }) else { return false }
            return try vault.pendingRotation == nil || rotation.resumeIfPending()?.succeeded == true
        }
        let report = try rotation.adopt(dataKey, generation: generation)
        try items.load()
        try folders.load()
        return report?.succeeded == true
    }

    private func preparePush(for peerId: String, generation: Int) throws -> (SyncMessage, PendingPush) {
        let since = try database.cursor(peerId).pushed
        let deltas = try localDeltas(since: since)
        let envelopeId = try crypto.randomIdentifier()
        let mark = deltas.last?.updatedAt ?? since
        return (
            .push(envelopeId: envelopeId, deltas: deltas, highWaterMark: mark, sentAt: now(), generation: generation),
            PendingPush(envelopeId: envelopeId, since: since, highWaterMark: mark, known: Set(deltas.map(RecordVersion.init)))
        )
    }

    private func localDeltas(since updatedAt: Int64) throws -> [RecordDelta] {
        try (database.records(.item, changedSince: updatedAt).map { RecordDelta($0, kind: .item) }
            + database.records(.folder, changedSince: updatedAt).map { RecordDelta($0, kind: .folder) })
            .sorted { $0.updatedAt < $1.updatedAt }
    }

    private func finish(_ pending: PendingPush, applied: [RecordDelta], with peerId: String) throws {
        let known = pending.known.union(applied.map(RecordVersion.init))
        let missed = try localDeltas(since: pending.since).first { delta in
            delta.updatedAt <= pending.highWaterMark && !known.contains(RecordVersion(delta))
        }
        let reached = missed.map { $0.updatedAt - 1 } ?? pending.highWaterMark
        var cursor = try database.cursor(peerId)
        cursor.pushed = cursor.pushed < pending.since ? min(cursor.pushed, reached) : reached
        try database.setCursor(cursor, for: peerId)
        try peers.markSynced(peerId)
    }

    private func absorb(_ deltas: [RecordDelta], envelopeId: String, highWaterMark: Int64, from peerId: String) throws {
        try database.transaction {
            if try !database.isProcessed(envelopeId) {
                for delta in deltas { try merge(delta, from: peerId) }
                try database.markProcessed(envelopeId, from: peerId, at: now())
            }
            var cursor = try database.cursor(peerId)
            cursor.pulled = highWaterMark
            try database.setCursor(cursor, for: peerId)
        }
        try folders.load()
        try items.load()
    }

    private func merge(_ delta: RecordDelta, from peerId: String) throws {
        let table: WaultDatabase.RecordTable = delta.kind == .item ? .item : .folder
        let local = try database.record(delta.id, in: table)
        guard MergeEngine.decide(local.map { RecordDelta($0, kind: delta.kind) }, delta) == .takeIncoming else { return }
        let row = RecordRow(delta)
        guard try local == nil || opens(row, delta.kind) else { return }
        try database.upsert(row, into: table)
        try database.reopenCursors(before: delta.updatedAt, except: peerId)
    }

    private func opens(_ row: RecordRow, _ kind: RecordKind) throws -> Bool {
        guard let generation = codec.generation(of: row.payload) else { return false }
        return try vault.withDataKey(generation: generation) { key in
            switch kind {
            case .item: (try? codec.openItem(row.sealed, dataKey: key)) != nil
            case .folder: (try? codec.openFolder(row.sealed, dataKey: key)) != nil
            }
        } ?? false
    }

    private func remember(_ advertised: Data, from peerId: String, dialed: Bool, remoteHost: String?) throws {
        let texts = String(decoding: advertised, as: UTF8.self).split(separator: ",").map { KotlinText.trimmed(String($0)) }
        let candidates = texts.compactMap(LanAddress.init)
        let current = try peers.peer(peerId)?.lanAddress.flatMap(LanAddress.init)
        let keepsCurrent = current != nil && (dialed || candidates.contains { $0 == current })
        let preferred = candidates.first { $0.host == remoteHost } ?? candidates.first
        try peers.setAddresses(peerId, lan: keepsCurrent ? nil : preferred?.text, onion: texts.first { OnionPeer($0) != nil })
    }

    private func send(_ message: SyncMessage, _ link: any SyncConnection, _ peerId: String) async throws {
        guard let peer = try peers.peer(peerId), let frame = try peers.seal(message, for: peer) else { throw VaultFailure.locked }
        try await link.send(frame)
    }

    private func receive(_ link: any SyncConnection, _ peerId: String) async throws -> SyncMessage? {
        guard let frame = try await link.receive() else { return nil }
        return try open(frame, from: peerId)
    }

    private func open(_ frame: Data, from peerId: String) throws -> SyncMessage? {
        guard let peer = try peers.peer(peerId) else { return nil }
        return try peers.open(frame, from: peer)
    }
}

private extension RecordDelta {
    init(_ row: RecordRow, kind: RecordKind) {
        self.init(
            kind: kind, id: row.id, payload: row.payload, revision: row.revision, createdAt: row.createdAt,
            updatedAt: row.updatedAt, updatedBy: row.updatedBy, deleted: row.deleted
        )
    }
}

private extension RecordRow {
    init(_ delta: RecordDelta) {
        self.init(
            id: delta.id, payload: delta.payload, revision: delta.revision, createdAt: delta.createdAt,
            updatedAt: delta.updatedAt, updatedBy: delta.updatedBy, deleted: delta.deleted
        )
    }
}
