import Foundation
import StadeCrypto

struct PairingCodePrompt: Equatable, Sendable {
    let attemptsLeft: Int
    let previousRejected: Bool
}

public enum PairingFailure: Equatable, Sendable {
    case unrecognisedCode
    case updateRequired
    case noNetwork
    case unreachable
    case declined
    case peerDeclined
    case timedOut
    case notEligible
    case removedHere
    case vaultNotEmpty
    case differentKey
    case interrupted
}

enum PairingOutcome: Equatable, Sendable {
    case paired(label: String)
    case failed(PairingFailure)
}

private enum JoinDecision {
    case proceed(Data)
    case failed(PairingFailure)
}

private enum JoinEvent {
    case proof(Data?)
    case answer(Bool)
}

extension VaultSession {
    private static let stepSeconds = 30.0
    private static let confirmSeconds = 180.0
    private static let codeAttempts = 3

    public func canJoinVault() throws -> Bool {
        try isUnlocked && vault.canAdoptPairedKey && peers.canAdoptVault()
    }

    func pairingOffer(vaultId: String? = nil, address: String?, onion: String? = nil) throws -> PairingOffer {
        guard isUnlocked, let vaultId = vaultId ?? vault.vaultId else { throw VaultFailure.locked }
        let local = try device.device()
        return PairingOffer(
            vaultId: vaultId, deviceId: local.id, label: local.label, platform: local.platform,
            signingKey: local.signing.publicKey, agreementKey: local.agreement.publicKey,
            onionAddress: onion, lanAddress: address, nonce: try CoreCrypto.randomBytes(32)
        )
    }

    func hostPairing(
        _ link: any SyncConnection, offer: PairingOffer,
        admit: @Sendable () async -> Bool, enterCode: @Sendable (PairingCodePrompt) async -> String?
    ) async -> PairingOutcome {
        do {
            return try await host(link, offer, admit, enterCode)
        } catch {
            return .failed(.interrupted)
        }
    }

    func joinPairing(
        _ link: any SyncConnection, host: PairingOffer, offer: PairingOffer, confirm: @escaping @Sendable (String) async -> Bool
    ) async -> PairingOutcome {
        do {
            return try await join(link, host, offer, confirm)
        } catch {
            return .failed(.interrupted)
        }
    }

    private func host(
        _ link: any SyncConnection, _ offer: PairingOffer,
        _ admit: @Sendable () async -> Bool, _ enterCode: @Sendable (PairingCodePrompt) async -> String?
    ) async throws -> PairingOutcome {
        guard let metadata = try await link.receive(within: Self.stepSeconds) else { return .failed(.timedOut) }
        guard let peer = PairingOffer(metadata: metadata) else { return .failed(.updateRequired) }
        guard try isEligible(peer, with: offer) || (isSameVault(peer, offer) && peers.wasRemoved(peer)) else { return .failed(.notEligible) }
        guard await admit() else { return .failed(.interrupted) }
        let exchange = HybridPairing.context(host: offer, joiner: peer, linkBinding: try await link.linkBinding())
        let pairing = try HybridPairing(role: .host, local: device.device(), peer: peer, context: exchange)

        guard let frame = try await link.receive(within: Self.stepSeconds) else { return .failed(.timedOut) }
        guard let remote = HybridOffer(wire: frame) else { return .failed(.updateRequired) }
        try await link.send(pairing.offer.wire)
        try await link.send(pairing.contribute(remote).wire)
        guard let answer = try await link.receive(within: Self.stepSeconds) else { return .failed(.timedOut) }
        guard let contribution = HybridContribution(wire: answer) else { return .failed(.interrupted) }
        let secrets = try pairing.finish(contribution)

        guard try await verifiesCode(secrets, enterCode) else {
            try await link.send(PairingWire.declined)
            return .failed(.declined)
        }
        secrets.approve()
        try await link.send(secrets.confirmation())
        guard let proof = try await link.receive(within: Self.confirmSeconds) else { return .failed(.timedOut) }
        if proof == PairingWire.declined { return .failed(.peerDeclined) }
        guard try secrets.confirmPeer(proof) else { return .failed(.interrupted) }

        let generation = vault.keyGeneration
        var root = try secrets.secret(.persistentPeer)
        defer { root.erase() }
        let ratchet = try secrets.ratchet()
        let sealed = try vault.withDataKey {
            try secrets.seal(dataKey: $0, generation: generation, nonce: CoreCrypto.randomBytes(12))
        }
        try await link.send(PairingWire.bigEndian(generation) + sealed)
        guard let receipt = try await link.receive(within: Self.stepSeconds) else { return .failed(.timedOut) }
        guard ConstantTime.equals(try secrets.secret(.receipt), receipt), vault.keyGeneration == generation else {
            return .failed(.interrupted)
        }
        try peers.remember(peer, root: root, kem: remote.ratchetKemKey, ratchet: ratchet, isInitiator: true)
        return .paired(label: peer.label)
    }

    private func join(
        _ link: any SyncConnection, _ host: PairingOffer, _ offer: PairingOffer, _ confirm: @escaping @Sendable (String) async -> Bool
    ) async throws -> PairingOutcome {
        guard try !peers.wasRemoved(host) else { return .failed(.removedHere) }
        guard try isEligible(host, with: offer) else { return .failed(.notEligible) }
        let isRenewal = try peers.knows(host)
        guard try isRenewal || canJoinVault() else { return .failed(.vaultNotEmpty) }

        let context = HybridPairing.context(host: host, joiner: offer, linkBinding: try await link.linkBinding())
        try await link.send(offer.metadata)
        let pairing = try HybridPairing(role: .joiner, local: device.device(), peer: host, context: context)
        try await link.send(pairing.offer.wire)
        guard let frame = try await link.receive(within: Self.stepSeconds) else { return .failed(.timedOut) }
        guard let remote = HybridOffer(wire: frame) else { return .failed(.updateRequired) }
        guard let answer = try await link.receive(within: Self.stepSeconds) else { return .failed(.timedOut) }
        guard let contribution = HybridContribution(wire: answer) else { return .failed(.interrupted) }
        try await link.send(pairing.contribute(remote).wire)
        let secrets = try pairing.finish(contribution)

        let proof: Data
        switch await decide(link, code: try secrets.comparisonCode(), confirm) {
        case .proceed(let received): proof = received
        case .failed(let failure): return .failed(failure)
        }
        secrets.approve()
        guard try secrets.confirmPeer(proof) else { return .failed(.interrupted) }
        var root = try secrets.secret(.persistentPeer)
        defer { root.erase() }
        let ratchet = try secrets.ratchet()
        try await link.send(secrets.confirmation())

        guard let transfer = try await link.receive(within: Self.stepSeconds) else { return .failed(.timedOut) }
        guard transfer.count == 4 + PairingSecrets.sealedKeySize else { return .failed(.interrupted) }
        let generation = transfer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard generation <= Int(Int32.max),
              var dataKey = try secrets.open(sealedKey: Data(transfer.dropFirst(4)), generation: generation)
        else { return .failed(.interrupted) }
        defer { dataKey.erase() }
        if isRenewal {
            guard try holds(dataKey, generation: generation) else {
                return .failed(.differentKey)
            }
            try peers.remember(host, root: root, kem: remote.ratchetKemKey, ratchet: ratchet, isInitiator: false)
        } else {
            guard try canJoinVault() else { return .failed(.vaultNotEmpty) }
            try peers.adopt(
                dataKey: dataKey, generation: generation, from: host, root: root, kem: remote.ratchetKemKey, ratchet: ratchet
            )
        }
        try await link.send(secrets.secret(.receipt))
        return .paired(label: host.label)
    }

    private func isEligible(_ peer: PairingOffer, with own: PairingOffer) throws -> Bool {
        try isSameVault(peer, own) && peers.isEligible(peer)
    }

    private func isSameVault(_ peer: PairingOffer, _ own: PairingOffer) -> Bool {
        own.vaultId == peer.vaultId && own.deviceId != peer.deviceId
    }

    private func holds(_ dataKey: Data, generation: Int) throws -> Bool {
        guard generation > vault.keyGeneration else {
            return try generation == vault.keyGeneration && vault.withDataKey { ConstantTime.equals($0, dataKey) }
        }
        let report = try rotation.adopt(dataKey, generation: generation)
        try items.load()
        try folders.load()
        return report?.succeeded == true
    }

    private func verifiesCode(
        _ secrets: PairingSecrets, _ enterCode: @Sendable (PairingCodePrompt) async -> String?
    ) async throws -> Bool {
        for attempt in 0..<Self.codeAttempts {
            let prompt = PairingCodePrompt(attemptsLeft: Self.codeAttempts - attempt, previousRejected: attempt > 0)
            guard let entered = await enterCode(prompt) else { return false }
            if try secrets.matches(comparisonCode: entered) { return true }
        }
        return false
    }

    private func decide(
        _ link: any SyncConnection, code: String, _ confirm: @escaping @Sendable (String) async -> Bool
    ) async -> JoinDecision {
        await withTaskGroup(of: JoinEvent.self) { group in
            group.addTask { .proof((try? await link.receive(within: Self.confirmSeconds)) ?? nil) }
            group.addTask { .answer(await confirm(code)) }
            var proof: Data?, approved = false
            for await event in group {
                switch event {
                case .proof(let received):
                    guard let received, received != PairingWire.declined else {
                        group.cancelAll()
                        return .failed(received == nil ? .timedOut : .peerDeclined)
                    }
                    proof = received
                case .answer(let accepted):
                    guard accepted else {
                        try? await link.send(PairingWire.declined)
                        await link.close()
                        return .failed(.declined)
                    }
                    approved = true
                }
                if approved, let proof { return .proceed(proof) }
            }
            return .failed(.interrupted)
        }
    }
}
