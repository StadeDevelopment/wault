import Foundation
import StadeTor
import Testing
@testable import WaultKit

protocol CrossingParty: SyncConnection {
    var side: Crossing.Side { get }
    func deliver() async
}

actor Crossing {
    enum Side { case first, second }

    private var held: [Side: any CrossingParty] = [:]
    private var isOpen = false
    private let refused: Side?

    init(refused: Side? = nil) { self.refused = refused }

    func arrive(_ link: any CrossingParty) async {
        if isOpen {
            await link.deliver()
            return
        }
        held[link.side] = link
        guard held.count == 2 else { return }
        let links = held
        held = [:]
        for (side, link) in links where side != refused { await link.deliver() }
        if let refused { await links[refused]?.close() }
    }

    func open() async {
        isOpen = true
        let links = held.values
        held = [:]
        for link in links { await link.deliver() }
    }
}

actor CrossingLink: CrossingParty {
    private static let turnFrame = 3
    private static let greeting = Data("WAULT-SYNC/2".utf8)

    nonisolated let side: Crossing.Side
    nonisolated let remoteHost: String? = nil
    private let link: any SyncConnection
    private let crossing: Crossing
    private var count = 0
    private var held: [Data] = []
    private var delivers = true

    init(_ link: any SyncConnection, _ side: Crossing.Side, _ crossing: Crossing) {
        self.link = link
        self.side = side
        self.crossing = crossing
    }

    func send(_ frame: Data) async throws {
        if count == 0, !frame.starts(with: Self.greeting) { count = Self.turnFrame + 1 }
        let index = count
        count += 1
        if index == Self.turnFrame - 1 { delivers = false }
        guard !delivers else {
            try await link.send(frame)
            return
        }
        held.append(frame)
        if index == Self.turnFrame { await crossing.arrive(self) }
    }

    func deliver() async {
        delivers = true
        let frames = held
        held = []
        for frame in frames { try? await link.send(frame) }
    }

    func receive() async throws -> Data? { try await link.receive() }
    func linkBinding() async throws -> Data? { try await link.linkBinding() }
    func close() async { await link.close() }
}

actor CrossingRounds {
    private(set) var current: Crossing?
    private var served: Bool?
    private var waiter: CheckedContinuation<Bool, Never>?

    func begin(_ crossing: Crossing) {
        current = crossing
        served = nil
    }

    func finish(_ completed: Bool) {
        served = completed
        waiter?.resume(returning: completed)
        waiter = nil
    }

    func outcome() async -> Bool {
        if let served { return served }
        return await withCheckedContinuation { waiter = $0 }
    }
}

actor HeldIncoming: CrossingParty {
    private static let addressFrame = 2

    nonisolated let side = Crossing.Side.second
    nonisolated let remoteHost: String? = nil
    private let link: any SyncConnection
    private let crossing: Crossing
    private var count = 0
    private var ahead: Data?
    private var isReleased = false
    private var waiter: CheckedContinuation<Void, Never>?

    init(_ link: any SyncConnection, _ crossing: Crossing) {
        self.link = link
        self.crossing = crossing
    }

    func receive() async throws -> Data? {
        if let frame = ahead {
            ahead = nil
            return frame
        }
        let frame = try await link.receive()
        count += 1
        guard count - 1 == Self.addressFrame else { return frame }
        ahead = try await link.receive()
        await crossing.arrive(self)
        if !isReleased { await withCheckedContinuation { waiter = $0 } }
        return frame
    }

    func deliver() {
        isReleased = true
        waiter?.resume()
        waiter = nil
    }

    func send(_ frame: Data) async throws { try await link.send(frame) }
    func linkBinding() async throws -> Data? { try await link.linkBinding() }
    func close() async { await link.close() }
}

actor CrossingNetwork: OnionNetwork {
    private let network: MemoryOnionNetwork
    private let side: Crossing.Side
    private let crossing: Crossing

    init(_ directory: MemoryOnionNetwork.Directory, _ side: Crossing.Side, _ crossing: Crossing) {
        network = MemoryOnionNetwork(directory)
        self.side = side
        self.crossing = crossing
    }

    func start(_ key: OnionServiceKey, _ serve: @escaping @Sendable (any SyncConnection) async -> Void) async {
        await network.start(key, serve)
    }

    func waitUntilPublished() async -> Bool { await network.waitUntilPublished() }

    func connect(_ peer: OnionPeer) async -> (any SyncConnection)? {
        guard let link = await network.connect(peer) else { return nil }
        return CrossingLink(link, side, crossing)
    }

    func suspend() async { await network.suspend() }
    func resume() async { await network.resume() }
    func stop() async { await network.stop() }
    func erase() async -> Bool { await network.erase() }
}

@MainActor
@Suite("Simultaneous sync", .serialized, .timeLimit(.minutes(1)))
struct SimultaneousSyncTests {
    private func dial(_ node: Node, _ peer: Node, _ link: any SyncConnection) async throws -> Bool {
        let completed = await node.session.synchronize(link, peer: try await peer.session.deviceId(), addresses: [])
        await link.close()
        return completed
    }

    private func serve(_ node: Node, _ link: any SyncConnection) async throws -> Bool {
        let first = try await link.receive()
        return await node.session.synchronize(link, first: first, addresses: [])
    }

    private func pairedNodes() async throws -> (Node, Node) {
        let host = try await Node("Host"), joiner = try await Node("Joiner")
        #expect(try await pair(host, joiner).0 == .paired(label: "Joiner"))
        _ = try await host.add("From host")
        _ = try await joiner.add("From joiner")
        return (host, joiner)
    }

    @Test(arguments: [nil, Crossing.Side.first, .second])
    func crossingDialsLeaveBothPeersInSync(refused: Crossing.Side?) async throws {
        let (host, joiner) = try await pairedNodes()
        let crossing = Crossing(refused: refused)
        let one = MemoryLink.pair(), two = MemoryLink.pair()
        async let hostDials = dial(host, joiner, CrossingLink(one.0, .first, crossing))
        async let joinerServes = serve(joiner, one.1)
        async let joinerDials = dial(joiner, host, CrossingLink(two.0, .second, crossing))
        async let hostServes = serve(host, two.1)
        let served = try await (joinerServes, hostServes)
        await one.1.close()
        await two.1.close()
        let first = try await (hostDials, served.0), second = try await (joinerDials, served.1)

        #expect(first == (true, true) || second == (true, true), "first \(first) second \(second)")
        #expect(await host.titles() == ["From host", "From joiner"])
        #expect(await joiner.titles() == ["From host", "From joiner"])

        _ = try await joiner.add("Later")
        let later = MemoryLink.pair()
        async let laterServed = serve(host, later.1)
        #expect(try await dial(joiner, host, later.0))
        #expect(try await laterServed)
        #expect(await host.titles() == ["From host", "From joiner", "Later"])
    }

    @Test func peersThatDialEachOtherAfterPairingGetTheirRecords() async throws {
        let directory = MemoryOnionNetwork.Directory(), crossing = Crossing()
        let host = try await Node("Host"), joiner = try await Node("Joiner")
        _ = try await host.add("Shared")
        try await host.session.setUsesLocalNetwork(false)
        try await joiner.session.setUsesLocalNetwork(false)
        let hostLink = DeviceLink(firstPort: 17991, localAddresses: { _ in [] }, onion: CrossingNetwork(directory, .first, crossing))
        let joinLink = DeviceLink(firstPort: 17996, localAddresses: { _ in [] }, onion: CrossingNetwork(directory, .second, crossing))
        await hostLink.start(host.session)
        await joinLink.start(joiner.session)
        defer {
            hostLink.stop()
            joinLink.stop()
        }
        hostLink.hostPairing()
        try await reach(hostLink) { if case .showing = $0 { true } else { false } }
        guard case .showing(let code, _) = hostLink.stage else { return }
        joinLink.join(code)
        try await reach(joinLink) { if case .confirming = $0 { true } else { false } }
        guard case .confirming(let digits) = joinLink.stage else { return }
        try await reach(hostLink) { $0 == .enteringCode(attemptsLeft: 3, rejected: false) }
        joinLink.confirm(true)
        hostLink.submit(code: digits)
        try await reach(hostLink) { $0 == .done(label: "Joiner") }
        try await reach(joinLink) { $0 == .done(label: "Host") }
        for _ in 0..<500 where await joiner.titles().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await joiner.titles() == ["Shared"], "host \(hostLink.phases.values) joiner \(joinLink.phases.values)")

        await crossing.open()
        let links = [hostLink, joinLink]
        for _ in 0..<500 where !links.allSatisfy({ Array($0.phases.values) == [.succeeded] }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(links.map { Array($0.phases.values) } == [[.succeeded], [.succeeded]])
    }

    private func reach(_ link: DeviceLink, _ matches: (PairingStage) -> Bool) async throws {
        for _ in 0..<1500 {
            if matches(link.stage) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("stage \(link.stage)")
    }
}
