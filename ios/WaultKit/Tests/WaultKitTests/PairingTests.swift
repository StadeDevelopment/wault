import Foundation
import StadeCrypto
import StadeStorage
import Testing
@testable import WaultKit

actor Mailbox {
    private var frames: [Data] = []
    private var waiter: CheckedContinuation<Data?, Never>?
    private var closed = false

    func put(_ frame: Data) {
        guard !closed else { return }
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: frame)
        } else {
            frames.append(frame)
        }
    }

    func take() async -> Data? {
        if !frames.isEmpty { return frames.removeFirst() }
        if closed { return nil }
        return await withCheckedContinuation { waiter = $0 }
    }

    func close() {
        closed = true
        waiter?.resume(returning: nil)
        waiter = nil
    }
}

actor MemoryLink: SyncConnection {
    private let input: Mailbox
    private let output: Mailbox
    private let binding: Data
    private let tamper: (@Sendable (Int, Data) -> Data)?
    private var count = 0
    nonisolated let remoteHost: String? = "192.0.2.1"

    init(input: Mailbox, output: Mailbox, binding: Data, tamper: (@Sendable (Int, Data) -> Data)? = nil) {
        self.input = input
        self.output = output
        self.binding = binding
        self.tamper = tamper
    }

    static func pair(
        bindings: (Data, Data) = (Data(repeating: 7, count: 32), Data(repeating: 7, count: 32)),
        tamperFirst: (@Sendable (Int, Data) -> Data)? = nil
    ) -> (MemoryLink, MemoryLink) {
        let a = Mailbox(), b = Mailbox()
        return (
            MemoryLink(input: a, output: b, binding: bindings.0, tamper: tamperFirst),
            MemoryLink(input: b, output: a, binding: bindings.1)
        )
    }

    func send(_ frame: Data) async {
        let index = count
        count += 1
        await output.put(tamper?(index, frame) ?? frame)
    }

    func receive() async -> Data? { await input.take() }

    func linkBinding() -> Data? { binding }

    func close() async {
        await output.close()
        await input.close()
    }
}

actor CodeBox {
    private var code: String?
    private var waiters: [CheckedContinuation<String, Never>] = []

    func put(_ value: String) {
        guard code == nil else { return }
        code = value
        waiters.forEach { $0.resume(returning: value) }
        waiters = []
    }

    func take() async -> String {
        if let code { return code }
        return await withCheckedContinuation { waiters.append($0) }
    }
}

final class Node: Sendable {
    let session: VaultSession
    let directory: URL
    let clock: TestClock

    init(_ label: String, clock: TestClock = TestClock()) async throws {
        directory = try temporaryDirectory()
        self.clock = clock
        session = try VaultSession(directory: directory, parameters: fastParameters, deviceLabel: label, now: { clock.now })
        _ = try await session.create("synthetic master password")
    }

    func titles() async -> [String] { await session.snapshot().items.map(\.title) }

    func add(_ title: String) async throws -> VaultItem {
        try await session.createItem(.note(NoteContent(title: title)))
    }
}

func pair(
    _ host: Node, _ joiner: Node, links: (MemoryLink, MemoryLink) = MemoryLink.pair(),
    typing: @escaping @Sendable (String, Int) -> String? = { code, _ in code }, approves: Bool = true
) async throws -> (PairingOutcome, PairingOutcome) {
    let offer = try await host.session.pairingOffer(address: "lan://192.0.2.1:7901")
    let shown = try #require(PairingOffer(code: offer.code))
    let answer = try await joiner.session.pairingOffer(vaultId: shown.vaultId, address: nil)
    let box = CodeBox()
    async let hosted = {
        let outcome = await host.session.hostPairing(links.0, offer: offer, admit: { true }) { prompt in
            await typing(box.take(), prompt.attemptsLeft)
        }
        await links.0.close()
        return outcome
    }()
    async let joined = {
        let outcome = await joiner.session.joinPairing(links.1, host: shown, offer: answer) { code in
            await box.put(code)
            return approves
        }
        await box.put("")
        await links.1.close()
        return outcome
    }()
    return await (hosted, joined)
}

@discardableResult
func synchronize(_ from: Node, _ to: Node, links: (MemoryLink, MemoryLink) = MemoryLink.pair()) async throws -> (Bool, Bool) {
    let peer = try await to.session.deviceId()
    async let dialed = from.session.synchronize(links.0, peer: peer, addresses: [])
    let first = await links.1.receive()
    guard let first else {
        await links.1.close()
        return (await dialed, false)
    }
    let served = await to.session.synchronize(links.1, first: first, addresses: [LanAddress(host: "192.0.2.9", port: 7901)])
    await links.1.close()
    return (await dialed, served)
}

@Suite("Pairing and sync between two vaults", .timeLimit(.minutes(1)))
struct PairingTests {
    @Test func aJoinedVaultOffersARecoveryKeyThatOpensTheSharedRecords() async throws {
        let host = try await Node("Host"), joiner = try await Node("Joiner")
        _ = try await host.add("Shared")
        #expect(try await pair(host, joiner) == (.paired(label: "Joiner"), .paired(label: "Host")))
        #expect(try await synchronize(joiner, host) == (true, true))
        let key = try #require(try await joiner.session.pendingRecoveryKey())
        await joiner.session.lock()
        #expect(try await joiner.session.unlockWithRecoveryKey(key) == .success)
        #expect(await joiner.titles() == ["Shared"])
        #expect(try await joiner.session.pairedDevices().count == 1)
    }

    @Test func aNewDeviceAdoptsTheVaultAndSyncsBothWays() async throws {
        let host = try await Node("Host"), joiner = try await Node("Joiner")
        _ = try await host.add("From host")
        #expect(try await joiner.session.canJoinVault())
        let outcome = try await pair(host, joiner)
        #expect(outcome == (.paired(label: "Joiner"), .paired(label: "Host")))
        #expect(try await synchronize(joiner, host) == (true, true))
        #expect(await joiner.titles() == ["From host"])
        _ = try await joiner.add("From joiner")
        #expect(try await synchronize(joiner, host) == (true, true))
        #expect(await host.titles() == ["From host", "From joiner"])
        let item = try #require(await host.session.snapshot().items.first)
        try await host.session.deleteItem(item.id)
        #expect(try await synchronize(host, joiner) == (true, true))
        #expect(await joiner.titles() == ["From joiner"])
        #expect(try await !joiner.session.canJoinVault())

        await joiner.session.lock()
        #expect(try await joiner.session.unlock("synthetic master password") == .success)
        #expect(await joiner.titles() == ["From joiner"])
        #expect(try await synchronize(joiner, host) == (true, true))
        #expect(try await joiner.session.pairedDevices().map(\.address) == ["lan://192.0.2.1:7901"])
    }

    @Test func theRecoveryKeyOfAnAdoptedVaultStillWorks() async throws {
        let host = try await Node("Host")
        let directory = try temporaryDirectory()
        let session = try VaultSession(directory: directory, parameters: fastParameters, deviceLabel: "Joiner")
        let key = try await session.create("synthetic master password").recoveryKey
        let shown = try await host.session.pairingOffer(address: nil)
        let answer = try await session.pairingOffer(vaultId: shown.vaultId, address: nil)
        let links = MemoryLink.pair(), box = CodeBox()
        async let hosted = host.session.hostPairing(links.0, offer: shown, admit: { true }) { _ in await box.take() }
        let joined = await session.joinPairing(links.1, host: shown, offer: answer) { code in
            await box.put(code)
            return true
        }
        #expect(joined == .paired(label: "Host"))
        #expect(await hosted == .paired(label: "Joiner"))
        try await session.close()
        let reopened = try VaultSession(directory: directory, parameters: fastParameters, deviceLabel: "Joiner")
        #expect(try await reopened.unlockWithRecoveryKey(key) == .success)
        #expect(try await reopened.keyBytes() == host.session.keyBytes())
    }

    @Test func wrongCodesRefusalsAndNonEmptyVaultsAreNotPaired() async throws {
        let host = try await Node("Host"), joiner = try await Node("Joiner")
        #expect(try await pair(host, joiner, typing: { _, _ in "0000000000000000" }) == (.failed(.declined), .failed(.peerDeclined)))
        #expect(try await pair(host, joiner, typing: { _, _ in nil }) == (.failed(.declined), .failed(.peerDeclined)))
        let refused = try await pair(host, joiner, approves: false)
        #expect(refused.1 == .failed(.declined))
        #expect(refused.0 != .paired(label: "Joiner"))
        #expect(try await host.session.pairedDevices().isEmpty)
        #expect(try await joiner.session.canJoinVault())
        #expect(try await pair(host, joiner, typing: { code, left in left == 1 ? code.uppercased() : "x" }).0 == .paired(label: "Joiner"))

        let full = try await Node("Full")
        _ = try await full.add("Mine")
        #expect(try await pair(host, full).1 == .failed(.vaultNotEmpty))
        #expect(await full.titles() == ["Mine"])
    }

    @Test func aMiddlemanOrAlteredFrameStopsPairing() async throws {
        for index in 0..<2 {
            let host = try await Node("Host"), joiner = try await Node("Joiner")
            let links = MemoryLink.pair(tamperFirst: { count, frame in
                var frame = frame
                if count == index { frame[frame.count - 1] ^= 1 }
                return frame
            })
            let outcome = try await withDeadline(links) { try await pair(host, joiner, links: links) }
            #expect(outcome.0 != .paired(label: "Joiner"))
            #expect(outcome.1 != .paired(label: "Host"))
            #expect(try await joiner.session.canJoinVault())
        }
        let host = try await Node("Host"), joiner = try await Node("Joiner")
        let links = MemoryLink.pair(bindings: (Data(repeating: 1, count: 32), Data(repeating: 2, count: 32)))
        let outcome = try await withDeadline(links) { try await pair(host, joiner, links: links) }
        #expect(outcome.0 != .paired(label: "Joiner"))
        #expect(outcome.1 != .paired(label: "Host"))
    }

    @Test func pairingAgainKeepsTheVault() async throws {
        let host = try await Node("Host"), joiner = try await Node("Joiner")
        _ = try await pair(host, joiner)
        _ = try await joiner.add("Kept")
        #expect(try await pair(host, joiner) == (.paired(label: "Joiner"), .paired(label: "Host")))
        #expect(try await synchronize(host, joiner) == (true, true))
        #expect(await host.titles() == ["Kept"])
        #expect(try await host.session.pairedDevices().count == 1)
    }

    @Test func revokingRotatesTheKeyForTheRemainingDevices() async throws {
        let host = try await Node("Host"), kept = try await Node("Kept"), lost = try await Node("Lost")
        _ = try await host.add("One")
        _ = try await pair(host, kept)
        _ = try await pair(host, lost)
        try await synchronize(kept, host)
        try await synchronize(lost, host)
        let lostId = try await lost.session.deviceId()
        #expect(try await host.session.revokeDevice(lostId) == .revoked)
        _ = try await host.add("Two")
        #expect(try await synchronize(lost, host) == (false, false))
        #expect(await lost.titles() == ["One"])
        #expect(try await synchronize(kept, host) == (false, false))
        #expect(try await synchronize(host, kept) == (true, true))
        #expect(await kept.titles() == ["One", "Two"])
        #expect(await kept.session.keyGeneration == 1)
        #expect(try await synchronize(kept, host) == (true, true))
        #expect(try await pair(host, lost) == (.paired(label: "Lost"), .paired(label: "Host")))
    }

    @Test func aRemovedDeviceCanBePairedAgainAndCatchesUp() async throws {
        let host = try await Node("Host"), returning = try await Node("Returning")
        _ = try await host.add("Before")
        _ = try await pair(host, returning)
        try await synchronize(returning, host)
        #expect(try await host.session.revokeDevice(returning.session.deviceId()) == .revoked)
        _ = try await host.add("While away")
        _ = try await returning.add("Made away")
        #expect(try await pair(host, returning) == (.paired(label: "Returning"), .paired(label: "Host")))
        #expect(await returning.session.keyGeneration == host.session.keyGeneration)
        #expect(try await returning.session.keyBytes() == host.session.keyBytes())
        #expect(try await synchronize(returning, host) == (true, true))
        let expected: Set = ["Before", "While away", "Made away"]
        #expect(await Set(host.titles()) == expected)
        #expect(await Set(returning.titles()) == expected)
        #expect(try await host.session.pairedDevices().map(\.revoked) == [false])
    }

    @Test func aRemovedDeviceCannotHandItsOldKeyBack() async throws {
        let host = try await Node("Host"), removed = try await Node("Removed")
        _ = try await pair(host, removed)
        #expect(try await host.session.revokeDevice(removed.session.deviceId()) == .revoked)
        let key = try await host.session.keyBytes()
        let outcome = try await pair(removed, host)
        #expect(outcome.1 == .failed(.removedHere))
        #expect(outcome.0 != .paired(label: "Host"))
        #expect(try await host.session.keyBytes() == key)
        #expect(try await host.session.pairedDevices().map(\.revoked) == [true])
    }

    @Test func aStrangerCannotUseTheIdentityOfARemovedDevice() async throws {
        let host = try await Node("Host"), removed = try await Node("Removed"), stranger = try await Node("Stranger")
        _ = try await pair(host, removed)
        #expect(try await host.session.revokeDevice(removed.session.deviceId()) == .revoked)
        let offer = try await host.session.pairingOffer(address: nil)
        let own = try await stranger.session.pairingOffer(vaultId: offer.vaultId, address: nil)
        let forged = PairingOffer(
            vaultId: own.vaultId, deviceId: try await removed.session.deviceId(), label: own.label, platform: own.platform,
            signingKey: own.signingKey, agreementKey: own.agreementKey, onionAddress: nil, lanAddress: nil, nonce: own.nonce
        )
        let links = MemoryLink.pair()
        await links.1.send(forged.metadata)
        #expect(await host.session.hostPairing(links.0, offer: offer, admit: { true }, enterCode: { _ in nil }) == .failed(.notEligible))
    }

    @Test func foldersTravelWithTheirNamesIconsAndDeletion() async throws {
        let host = try await Node("Host"), joiner = try await Node("Joiner")
        _ = try await pair(host, joiner)
        let folder = try #require(try await host.session.apply(.create(name: "Bank", icon: "bank")))
        _ = try await host.session.createItem(.note(NoteContent(title: "Inside")), folderId: folder.id)
        #expect(try await synchronize(host, joiner) == (true, true))
        #expect(await joiner.session.snapshot().folders.map(\.name) == ["Bank"])
        #expect(await joiner.session.snapshot().folders.map(\.icon) == ["bank"])
        #expect(await joiner.session.snapshot().items.map(\.folderId) == [folder.id])
        _ = try await joiner.session.apply(.update(id: folder.id, name: "Banks", icon: "work"))
        #expect(try await synchronize(joiner, host) == (true, true))
        #expect(await host.session.snapshot().folders.map(\.name) == ["Banks"])
        _ = try await host.session.apply(.delete(id: folder.id))
        #expect(try await synchronize(host, joiner) == (true, true))
        #expect(await joiner.session.snapshot().folders.isEmpty)
        #expect(await joiner.titles() == ["Inside"])
    }

    @Test func aFolderFromASlowerClockStillTravelsAndSurvivesRotation() async throws {
        let fast = try await Node("Fast", clock: TestClock(9_000_000)), slow = try await Node("Slow", clock: TestClock(1_000_000))
        let other = try await Node("Other", clock: TestClock(2_000_000))
        _ = try await pair(fast, slow)
        _ = try await pair(fast, other)
        _ = try await fast.add("Fast")
        try await synchronize(fast, slow)
        try await synchronize(fast, other)
        let folder = try #require(try await slow.session.apply(.create(name: "Slow", icon: "folder")))
        let removed = try #require(try await slow.session.apply(.create(name: "Removed", icon: "folder")))
        _ = try await slow.session.apply(.delete(id: removed.id))
        try await synchronize(slow, fast)
        #expect(await fast.session.snapshot().folders.map(\.id) == [folder.id])
        #expect(try await fast.session.revokeDevice(slow.session.deviceId()) == .revoked)
        #expect(try await synchronize(fast, other) == (true, true))
        #expect(await other.session.snapshot().folders.map(\.name) == ["Slow"])
        let generation = await fast.session.keyGeneration
        let codec = ItemCodec(crypto: WaultCrypto())
        let rows = try await fast.session.folderRows()
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { codec.generation(of: $0.payload) == generation })
    }

    @Test func changesSurviveClockSkewAndARelayingDevice() async throws {
        let hub = try await Node("Hub", clock: TestClock(5_000_000)), left = try await Node("Left", clock: TestClock(9_000_000))
        let right = try await Node("Right", clock: TestClock(1_000_000))
        _ = try await pair(hub, left)
        _ = try await pair(hub, right)
        _ = try await left.add("Left")
        try await synchronize(left, hub)
        try await synchronize(right, hub)
        #expect(await right.titles() == ["Left"])
        let item = try await right.add("Right")
        try await synchronize(right, hub)
        try await synchronize(left, hub)
        #expect(await left.titles() == ["Left", "Right"])
        _ = try await right.session.updateItem(item.id, content: .note(NoteContent(title: "Right edited")), folderId: nil)
        try await synchronize(hub, right)
        try await synchronize(hub, left)
        #expect(await hub.titles() == ["Left", "Right edited"])
        #expect(await left.titles() == ["Left", "Right edited"])
    }

    @Test func aVaultInterruptedDuringAdoptionRecovers() throws {
        let directory = try ProtectedDirectory(url: temporaryDirectory())
        let vault = FileVault(directory: directory, crypto: WaultCrypto(), parameters: fastParameters, now: { 0 })
        _ = try vault.setup("synthetic master password")
        let original = try vault.withDataKey { Data($0) }, adopted = Data(repeating: 9, count: 32)
        struct Stop: Error {}
        #expect(throws: Stop.self) { try vault.adoptPairedKey(adopted, generation: 4, committed: { nil }) { _ in throw Stop() } }
        #expect(try vault.unlock("synthetic master password") == .success)
        #expect(try vault.withDataKey { Data($0) } == original)

        var marker: Data?
        #expect(throws: Stop.self) {
            try vault.adoptPairedKey(adopted, generation: 4, committed: { marker }) {
                marker = $0
                throw Stop()
            }
        }
        #expect(try vault.unlock("synthetic master password") == .success)
        #expect(try vault.withDataKey { Data($0) } == adopted)
        #expect(vault.keyGeneration == 4)
        try vault.recoverPairing(committed: marker)
        #expect(throws: VaultFailure.pairingRecoveryRequired) { try vault.recoverPairing(committed: Data(count: 32)) }
    }

    @Test func offersRejectAlteredText() async throws {
        let node = try await Node("Örnek \"aygıt\"")
        let offer = try await node.session.pairingOffer(address: "lan://192.0.2.1:7901")
        #expect(PairingOffer(code: " \(offer.code)\n") == offer)
        #expect(PairingOffer(code: offer.code + "AA") == nil)
        #expect(PairingOffer(code: offer.code.replacingOccurrences(of: "pair-v2", with: "pair")) == nil)
        #expect(PairingOffer.isLegacy("wault://pair?d=abc"))
        #expect(PairingOffer(metadata: offer.metadata + Data(" ".utf8)) == nil)
        #expect(QrImage.encode(offer.code) != nil)
    }

    @Test func addressesAreParsedStrictly() {
        #expect(LanAddress("192.168.1.4")?.text == "lan://192.168.1.4:7901")
        #expect(LanAddress(" lan://10.0.0.2:7903 ")?.port == 7903)
        for text in ["", "example.com", "192.168.1", "192.168.1.300", "1.2.3.4:0", "1.2.3.4:x", "1.2.3.4:1:2", "0.0.0.0", "224.0.0.1", "tor://a.onion", "::1"] {
            #expect(LanAddress(text) == nil, "\(text)")
        }
    }
}

private func withDeadline<Result>(_ links: (MemoryLink, MemoryLink), _ body: () async throws -> Result) async rethrows -> Result {
    let deadline = Task {
        try await Task.sleep(for: .seconds(2))
        await links.0.close()
        await links.1.close()
    }
    defer { deadline.cancel() }
    return try await body()
}
