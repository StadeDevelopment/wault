import Foundation
import Testing
@testable import WaultKit

@MainActor
@Suite("Local network link", .serialized, .timeLimit(.minutes(1)))
struct DeviceLinkTests {
    private static let loopback: @Sendable (UInt16) -> [LanAddress] = { [LanAddress(host: "127.0.0.1", port: $0)] }

    private func wait(_ link: DeviceLink, for matches: (PairingStage) -> Bool) async throws -> PairingStage {
        for _ in 0..<1500 {
            if matches(link.stage) { return link.stage }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("stage \(link.stage)")
        return link.stage
    }

    private func sync(_ link: DeviceLink, _ peer: String) async {
        for _ in 0..<500 where link.phases[peer] == .syncing { try? await Task.sleep(for: .milliseconds(10)) }
        await link.syncNow()
        for _ in 0..<500 where link.phases[peer] == .syncing { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func twoPeersPairAndSyncOverSockets() async throws {
        let host = try await Node("Host"), joiner = try await Node("Joiner")
        let item = LoginContent(title: "Large", username: "u", password: "p", notes: String(repeating: "ş", count: 200_000))
        try await host.session.createItem(.login(item))
        let hostLink = DeviceLink(firstPort: 17901, localAddresses: Self.loopback)
        let joinLink = DeviceLink(firstPort: 17901, localAddresses: Self.loopback)
        await hostLink.start(host.session)
        await joinLink.start(joiner.session)
        defer {
            hostLink.stop()
            joinLink.stop()
        }
        hostLink.hostPairing()
        guard case .showing(let code, let address) = try await wait(hostLink, for: { if case .showing = $0 { true } else { false } })
        else { return }
        #expect(address == "lan://127.0.0.1:17901")
        joinLink.join(code)
        guard case .confirming(let digits) = try await wait(joinLink, for: { if case .confirming = $0 { true } else { false } })
        else { return }
        #expect(digits.count == 16)
        _ = try await wait(hostLink) { $0 == .enteringCode(attemptsLeft: 3, rejected: false) }
        hostLink.submit(code: "nope")
        _ = try await wait(hostLink) { $0 == .enteringCode(attemptsLeft: 2, rejected: true) }
        joinLink.confirm(true)
        hostLink.submit(code: digits)
        _ = try await wait(hostLink) { $0 == .done(label: "Joiner") }
        _ = try await wait(joinLink) { $0 == .done(label: "Host") }
        for _ in 0..<500 where await joiner.titles().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await joiner.session.snapshot().items.map(\.content) == [.login(item)])

        _ = try await joiner.add("Back")
        for _ in 0..<500 where await host.titles().count < 2 {
            await joinLink.syncNow()
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await host.titles() == ["Back", "Large"])

        hostLink.stop()
        let id = try #require(try await joiner.session.pairedDevices().first?.id)
        for _ in 0..<100 where joinLink.phases[id] == .syncing { try await Task.sleep(for: .milliseconds(50)) }
        await joinLink.syncNow()
        #expect(joinLink.phases[id] == .unreachable)
    }

    @Test func invalidCodesAndCancellingEndCleanly() async throws {
        let node = try await Node("Host")
        let link = DeviceLink(firstPort: 17931, localAddresses: Self.loopback)
        await link.start(node.session)
        link.join("hello")
        #expect(try await wait(link, for: { !$0.isRunning }) == .failed(.unrecognisedCode))
        link.join("wault://pair?d=abc")
        #expect(try await wait(link, for: { !$0.isRunning }) == .failed(.updateRequired))
        let other = try await Node("Other")
        let offer = try await other.session.pairingOffer(address: "lan://127.0.0.1:17999")
        link.join(offer.code)
        #expect(try await wait(link, for: { !$0.isRunning }) == .failed(.unreachable))
        link.hostPairing()
        _ = try await wait(link) { if case .showing = $0 { true } else { false } }
        link.cancelPairing()
        #expect(link.stage == .idle)
        link.stop()
        let offline = DeviceLink(firstPort: 17931, localAddresses: { _ in [] })
        await offline.start(node.session)
        offline.hostPairing()
        #expect(try await wait(offline, for: { !$0.isRunning }) == .failed(.noNetwork))
        offline.stop()
    }

    @Test func switchesStopTheListenerAndTheDialler() async throws {
        let host = try await Node("Host"), joiner = try await Node("Joiner")
        let outcome = try await pair(host, joiner)
        #expect(outcome.0 == .paired(label: "Joiner"))
        let peer = try #require(try await joiner.session.pairedDevices().first)
        try await joiner.session.setAddress(try #require(LanAddress("127.0.0.1:17961")), of: peer.id)
        let hostLink = DeviceLink(firstPort: 17961, localAddresses: Self.loopback)
        let joinLink = DeviceLink(firstPort: 17971, localAddresses: Self.loopback)
        await hostLink.start(host.session)
        await joinLink.start(joiner.session)
        defer {
            hostLink.stop()
            joinLink.stop()
        }
        await sync(joinLink, peer.id)
        #expect(joinLink.phases[peer.id] == .succeeded)

        try await joiner.session.setUsesLocalNetwork(false)
        await joinLink.applySettings()
        await sync(joinLink, peer.id)
        #expect(joinLink.phases[peer.id] == .noAddress)
        joinLink.hostPairing()
        #expect(try await wait(joinLink, for: { !$0.isRunning }) == .failed(.noNetwork))
        try await joiner.session.setUsesLocalNetwork(true)
        await joinLink.applySettings()
        await sync(joinLink, peer.id)
        #expect(joinLink.phases[peer.id] == .succeeded)

        try await host.session.setSyncsDevices(false)
        await hostLink.applySettings()
        await sync(joinLink, peer.id)
        #expect(joinLink.phases[peer.id] == .unreachable)
        try await joiner.session.setSyncsDevices(false)
        await joinLink.applySettings()
        await sync(joinLink, peer.id)
        #expect(joinLink.phases.isEmpty)
    }
}
