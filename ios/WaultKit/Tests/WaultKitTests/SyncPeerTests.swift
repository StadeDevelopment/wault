import Foundation
import StadeCrypto
import Testing
@testable import WaultKit

@Suite("Sync peer authentication")
struct SyncPeerTests {
    struct Vector: Decodable {
        let binding: String?
        let initiatorId: String
        let responderId: String
        let initiatorSigningPublic: String
        let initiatorSigningPrivate: String
        let responderSigningPublic: String
        let responderSigningPrivate: String
        let initiatorPublic: String
        let initiatorPrivate: String
        let responderPublic: String
        let responderPrivate: String
        let responderRandom: String
        let framesFromInitiator: [String]
        let framesFromResponder: [String]

        func identity(_ initiator: Bool) -> SyncIdentity {
            SyncIdentity(
                id: initiator ? initiatorId : responderId,
                signingKey: SecretBytes(copying: Data(hex: initiator ? initiatorSigningPrivate : responderSigningPrivate))
            )
        }

        func peer(_ initiator: Bool) -> SyncPeer {
            SyncPeer(
                id: initiator ? initiatorId : responderId,
                signingKey: Data(hex: initiator ? initiatorSigningPublic : responderSigningPublic)
            )
        }

        func auth(_ initiator: Bool) -> SyncPeerAuth {
            let publicKey = Data(hex: initiator ? initiatorPublic : responderPublic)
            let privateKey = Data(hex: initiator ? initiatorPrivate : responderPrivate)
            let random = Data(hex: responderRandom)
            return SyncPeerAuth(
                agreement: { CoreKeyPair(publicKey: publicKey, privateKey: SecretBytes(copying: privateKey)) },
                random: { _ in random }
            )
        }
    }

    actor Script: SyncConnection {
        private var incoming: [Data]
        private let binding: Data?
        private(set) var sent: [Data] = []
        nonisolated let remoteHost: String? = nil

        init(_ incoming: [Data], binding: Data?) {
            self.incoming = incoming
            self.binding = binding
        }

        func send(_ frame: Data) { sent.append(frame) }
        func close() {}
        func receive() -> Data? { incoming.isEmpty ? nil : incoming.removeFirst() }
        func linkBinding() -> Data? { binding }
    }

    let vectors: [Vector]

    init() throws { vectors = try Golden.load("peer", as: [Vector].self) }

    @Test func swiftProducesAndAcceptsTheKotlinFrames() async throws {
        #expect(vectors.count == 2)
        for vector in vectors {
            let fromA = vector.framesFromInitiator.map { Data(hex: $0) }
            let fromB = vector.framesFromResponder.map { Data(hex: $0) }
            let binding = vector.binding.map { Data(hex: $0) }
            let a = Script(fromB, binding: binding)
            let left = try #require(await vector.auth(true).initiate(a, local: vector.identity(true), peer: vector.peer(false)))
            #expect(try await left.exchangeAddresses(a, local: Data("address-a".utf8)) == Data("address-b".utf8))
            #expect(await a.sent == fromA)
            await #expect(throws: SyncPeerError.self) { try await left.exchangeAddresses(a, local: Data()) }

            #expect(SyncPeerAuth.claimedPeer(fromA[0]) == vector.initiatorId)
            let b = Script(Array(fromA.dropFirst()), binding: binding)
            let right = try #require(
                await vector.auth(false).respond(b, first: fromA[0], local: vector.identity(false), peer: vector.peer(true))
            )
            #expect(try await right.exchangeAddresses(b, local: Data("address-b".utf8)) == Data("address-a".utf8))
            #expect(await b.sent == fromB)
        }
    }

    @Test func impostorsAndForeignLinksAreRefused() async throws {
        let vector = vectors[1]
        let fromA = vector.framesFromInitiator.map { Data(hex: $0) }
        let fromB = vector.framesFromResponder.map { Data(hex: $0) }
        let binding = Data(hex: try #require(vector.binding))

        let otherLink = Script(fromB, binding: Data(count: 32))
        #expect(try await vector.auth(true).initiate(otherLink, local: vector.identity(true), peer: vector.peer(false)) == nil)

        let wrongKey = SyncPeer(id: vector.responderId, signingKey: Data(hex: vector.initiatorSigningPublic))
        #expect(try await vector.auth(true).initiate(Script(fromB, binding: binding), local: vector.identity(true), peer: wrongKey) == nil)

        var forged = fromA[1]
        forged[0] ^= 1
        let responder = Script([forged], binding: binding)
        #expect(
            try await vector.auth(false).respond(responder, first: fromA[0], local: vector.identity(false), peer: vector.peer(true)) == nil
        )
        #expect(await responder.sent.count == 1)

        let stranger = SyncPeer(id: "device-C", signingKey: Data(hex: vector.initiatorSigningPublic))
        let silent = Script([], binding: binding)
        #expect(try await vector.auth(false).respond(silent, first: fromA[0], local: vector.identity(false), peer: stranger) == nil)
        #expect(await silent.sent.isEmpty)
        await #expect(throws: SyncPeerError.self) {
            try await vector.auth(true).initiate(Script([], binding: Data(count: 31)), local: vector.identity(true), peer: vector.peer(false))
        }
        for frame in [Data(), Data("WAULT-SYNC/2".utf8), fromA[0] + Data([0]), Data(fromA[0].dropLast())] {
            #expect(SyncPeerAuth.claimedPeer(frame) == nil)
        }
    }
}
