import Foundation
import StadeCrypto
import StadeTor
import Testing
@testable import WaultKit

final class BareLink: SyncConnection {
    let remoteHost: String? = nil
    private let link: MemoryLink

    init(_ link: MemoryLink) { self.link = link }

    func send(_ frame: Data) async { await link.send(frame) }
    func receive() async -> Data? { await link.receive() }
    func linkBinding() -> Data? { nil }
    func close() async { await link.close() }
}

actor MemoryOnionNetwork: OnionNetwork {
    actor Directory {
        private var services = [String: @Sendable (any SyncConnection) async -> Void]()

        func publish(_ label: String, _ serve: @escaping @Sendable (any SyncConnection) async -> Void) { services[label] = serve }
        func withdraw(_ label: String) { services[label] = nil }
        func service(_ label: String) -> (@Sendable (any SyncConnection) async -> Void)? { services[label] }
    }

    private let directory: Directory
    private var label: String?
    private var serve: (@Sendable (any SyncConnection) async -> Void)?
    private(set) var erased = false

    init(_ directory: Directory) { self.directory = directory }

    var isRunning: Bool { label != nil }

    func start(_ key: OnionServiceKey, _ serve: @escaping @Sendable (any SyncConnection) async -> Void) async {
        label = key.label
        self.serve = serve
        await directory.publish(key.label, serve)
    }

    func waitUntilPublished() async -> Bool { label != nil }

    func connect(_ peer: OnionPeer) async -> (any SyncConnection)? {
        guard label != nil, let serve = await directory.service(peer.label) else { return nil }
        let (near, far) = MemoryLink.pair()
        Task {
            await serve(BareLink(far))
            await far.close()
        }
        return BareLink(near)
    }

    func suspend() async { if let label { await directory.withdraw(label) } }
    func resume() async { if let label, let serve { await directory.publish(label, serve) } }

    func stop() async {
        if let label { await directory.withdraw(label) }
        label = nil
        serve = nil
    }

    func erase() async -> Bool {
        await stop()
        erased = true
        return true
    }
}

@MainActor
@Suite("Onion link", .serialized, .timeLimit(.minutes(1)))
struct OnionLinkTests {
    private func wait(_ link: DeviceLink, for matches: (PairingStage) -> Bool) async throws -> PairingStage {
        for _ in 0..<1500 {
            if matches(link.stage) { return link.stage }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("stage \(link.stage)")
        return link.stage
    }

    @Test func addressesAreReadStrictly() throws {
        let key = try OnionServiceKey(seed: SecretBytes(copying: Data(repeating: 7, count: 32)))
        let peer = try #require(OnionPeer("tor://\(key.label).onion:7901"))
        #expect(peer == OnionPeer(label: key.label))
        #expect(peer.text == "tor://\(key.label).onion:7901")
        #expect(OnionPeer(" TOR://\(key.label.uppercased()).ONION:7901 ") == peer)
        let changed = (key.label.first == "a" ? "b" : "a") + key.label.dropFirst()
        for text in [
            "tor://\(key.label).onion", "tor://\(key.label).onion:0", "tor://\(key.label).onion:70000",
            "tor://\(key.label):7901", "tor://\(changed).onion:7901", "lan://\(key.label).onion:7901",
            "tor://example.com:7901", "tor://\(key.label).onion:7901:1", ""
        ] { #expect(OnionPeer(text) == nil, "\(text)") }
    }

    @Test func everyDeviceKeepsItsOwnServiceKey() async throws {
        let node = try await Node("Host"), other = try await Node("Other")
        let label = try await node.session.onionServiceKey().label
        #expect(try await node.session.onionServiceKey().label == label)
        #expect(try await other.session.onionServiceKey().label != label)
        await node.session.lock()
        await #expect(throws: (any Error).self) { try await node.session.onionServiceKey() }
    }

    @Test func peersPairAndSyncWithoutALocalNetwork() async throws {
        let directory = MemoryOnionNetwork.Directory()
        let host = try await Node("Host"), joiner = try await Node("Joiner")
        let hostNetwork = MemoryOnionNetwork(directory), joinNetwork = MemoryOnionNetwork(directory)
        _ = try await host.add("Shared")
        try await host.session.setUsesLocalNetwork(false)
        try await joiner.session.setUsesLocalNetwork(false)
        let hostLink = DeviceLink(firstPort: 17981, localAddresses: { _ in [] }, onion: hostNetwork)
        let joinLink = DeviceLink(firstPort: 17986, localAddresses: { _ in [] }, onion: joinNetwork)
        await hostLink.start(host.session)
        await joinLink.start(joiner.session)
        defer {
            hostLink.stop()
            joinLink.stop()
        }
        #expect(await !hostNetwork.isRunning)
        hostLink.hostPairing()
        guard case .showing(let code, let address) = try await wait(hostLink, for: { if case .showing = $0 { true } else { false } })
        else { return }
        #expect(address == nil)
        joinLink.join(code)
        guard case .confirming(let digits) = try await wait(joinLink, for: { if case .confirming = $0 { true } else { false } })
        else { return }
        _ = try await wait(hostLink) { $0 == .enteringCode(attemptsLeft: 3, rejected: false) }
        joinLink.confirm(true)
        hostLink.submit(code: digits)
        _ = try await wait(hostLink) { $0 == .done(label: "Joiner") }
        _ = try await wait(joinLink) { $0 == .done(label: "Host") }
        for _ in 0..<500 where await joiner.titles().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await joiner.titles() == ["Shared"], "host \(hostLink.phases.values) joiner \(joinLink.phases.values)")

        let id = try #require(try await joiner.session.pairedDevices().first?.id)
        for _ in 0..<100 where joinLink.phases[id] == .syncing { try await Task.sleep(for: .milliseconds(50)) }
        hostLink.suspend()
        await hostLink.settled()
        await joinLink.syncNow()
        #expect(joinLink.phases[id] == .unreachable)
        hostLink.resume()
        await hostLink.settled()
        await joinLink.syncNow()
        #expect(joinLink.phases[id] == .succeeded)

        try await joiner.session.setSyncsDevices(false)
        await joinLink.applySettings()
        await joinLink.settled()
        #expect(await !joinNetwork.isRunning)
        hostLink.stop()
        await hostLink.settled()
        #expect(await !hostNetwork.isRunning)
        #expect(await hostLink.eraseNetworkState())
        #expect(await hostNetwork.erased)
    }
}
