import Foundation
import StadeCrypto
import Testing
@testable import WaultKit

@Suite("Sync formats of the Kotlin product")
struct SyncGoldenTests {
    struct Golden: Decodable {
        struct Message: Decodable {
            let type: String
            let json: String
        }

        struct Delta: Decodable {
            let kind: String
            let id: String
            let payload: String
            let revision: Int64
            let createdAt: Int64
            let updatedAt: Int64
            let updatedBy: String
            let deleted: Bool

            var value: RecordDelta {
                RecordDelta(
                    kind: RecordKind(rawValue: kind.lowercased())!, id: id, payload: Data(hex: payload), revision: revision,
                    createdAt: createdAt, updatedAt: updatedAt, updatedBy: updatedBy, deleted: deleted
                )
            }
        }

        struct Decision: Decodable {
            let local: Delta?
            let incoming: Delta
            let decision: String
        }

        struct Session: Decodable {
            let receiver: String
            let frames: [String]
            let plaintexts: [String]
            let sender: String
        }

        let messages: [Message]
        let decisions: [Decision]
        let associatedData: String
        let classic: Session
        let hybrid: Session
    }

    struct Link: Decodable {
        let aPublic: String
        let aPrivate: String
        let bPublic: String
        let bPrivate: String
        let exchangeA: String
        let binding: String
        let framesFromA: [String]
        let framesFromB: [String]
    }

    let golden: Golden

    init() throws { golden = try WaultKitTests.Golden.load("sync", as: Golden.self) }

    @Test func messagesRoundTripToTheSameText() throws {
        #expect(golden.messages.count == 8)
        for message in golden.messages {
            let decoded = try SyncMessage(decoding: Data(message.json.utf8))
            #expect(String(decoding: decoded.encoded, as: UTF8.self) == message.json)
        }
        #expect(throws: (any Error).self) { try SyncMessage(decoding: Data(#"{"kind":"unknown"}"#.utf8)) }
    }

    @Test func mergeDecisionsMatch() {
        #expect(golden.decisions.count == 90)
        for vector in golden.decisions {
            let decision = MergeEngine.decide(vector.local?.value, vector.incoming.value)
            #expect("\(decision)".lowercased() == vector.decision.lowercased())
        }
    }

    @Test(arguments: [false, true])
    func ratchetFramesFromKotlinOpenOutOfOrder(_ hybrid: Bool) throws {
        let session = hybrid ? golden.hybrid : golden.classic
        let context = Data(hex: golden.associatedData)
        var state = try JSONDecoder().decode(RatchetState.self, from: Data(session.receiver.utf8))
        #expect(String(decoding: state.encoded, as: UTF8.self) == session.receiver)
        for (frame, plaintext) in zip(session.frames, session.plaintexts) {
            let before = state
            #expect(DoubleRatchet.decrypt(&state, Data(hex: frame), associatedData: Data()) == nil)
            #expect(state == before)
            let opened = DoubleRatchet.decrypt(&state, Data(hex: frame), associatedData: context, requirePostQuantum: hybrid)
            #expect(opened.map { String(decoding: $0, as: UTF8.self) } == plaintext)
            #expect(DoubleRatchet.decrypt(&state, Data(hex: frame), associatedData: context) == nil)
        }
        if !hybrid {
            var strict = try JSONDecoder().decode(RatchetState.self, from: Data(session.receiver.utf8))
            #expect(DoubleRatchet.decrypt(&strict, Data(hex: session.frames[0]), associatedData: context, requirePostQuantum: true) == nil)
        }
        var sender = try JSONDecoder().decode(RatchetState.self, from: Data(session.sender.utf8))
        let reply = try DoubleRatchet.encrypt(&state, Data("reply".utf8), associatedData: context)
        #expect(DoubleRatchet.decrypt(&sender, reply, associatedData: context) == Data("reply".utf8))
        let answer = try DoubleRatchet.encrypt(&sender, Data("answer".utf8), associatedData: context)
        #expect(DoubleRatchet.decrypt(&state, answer, associatedData: context) == Data("answer".utf8))
    }

    @Test func linkFramesMatchInBothDirections() throws {
        let link = try WaultKitTests.Golden.load("link", as: Link.self)
        let a = CoreKeyPair(publicKey: Data(hex: link.aPublic), privateKey: SecretBytes(copying: Data(hex: link.aPrivate)))
        let b = CoreKeyPair(publicKey: Data(hex: link.bPublic), privateKey: SecretBytes(copying: Data(hex: link.bPrivate)))
        #expect(LinkEncryption.keyExchangeFrame(a.publicKey).hexadecimal == link.exchangeA)
        #expect(LinkEncryption.peerKey(in: Data(hex: link.exchangeA)) == a.publicKey)
        #expect(LinkEncryption.peerKey(in: a.publicKey) == nil)
        var fromA = try #require(LinkEncryption(own: a, peer: b.publicKey))
        var fromB = try #require(LinkEncryption(own: b, peer: a.publicKey))
        #expect(fromA.channelBinding.hexadecimal == link.binding)
        #expect(fromB.channelBinding.hexadecimal == link.binding)
        #expect(try ["one", "two"].map { try fromA.seal(Data($0.utf8)).hexadecimal } == link.framesFromA)
        #expect(try ["three", ""].map { try fromB.seal(Data($0.utf8)).hexadecimal } == link.framesFromB)
        #expect(link.framesFromB.map { fromA.open(Data(hex: $0)) } == [Data("three".utf8), Data()])
        #expect(fromB.open(Data(hex: link.framesFromA[1])) == nil)
        #expect(LinkEncryption(own: a, peer: a.publicKey) == nil)
        #expect(LinkEncryption(own: a, peer: Data(count: 32)) == nil)
    }
}
