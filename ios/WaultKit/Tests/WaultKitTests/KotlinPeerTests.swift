import Foundation
import Testing
@testable import WaultKit

private let interop = ProcessInfo.processInfo.environment["WAULT_INTEROP"].map(URL.init(fileURLWithPath:))

@MainActor
@Suite("Real Kotlin peer over loopback", .enabled(if: interop != nil), .timeLimit(.minutes(5)))
struct KotlinPeerTests {
    private func file(_ directory: String, _ name: String) -> URL {
        interop!.appendingPathComponent(directory).appendingPathComponent(name)
    }

    private func read(_ directory: String, _ name: String) async throws -> String {
        for _ in 0..<1800 {
            if let text = try? String(contentsOf: file(directory, name), encoding: .utf8), !text.isEmpty { return text }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CocoaError(.fileNoSuchFile)
    }

    private func wait(_ what: Comment, _ check: () async throws -> Bool) async throws {
        for _ in 0..<600 {
            if try await check() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record(what)
        throw CancellationError()
    }

    private func start(_ port: UInt16) async throws -> (Node, DeviceLink) {
        let node = try await Node("Swift", clock: TestClock(1_766_700_000_000))
        let link = DeviceLink(firstPort: port) { [LanAddress(host: "127.0.0.1", port: $0)] }
        await link.start(node.session)
        return (node, link)
    }

    @Test func joinsAKotlinVault() async throws {
        let directory = "kotlin-hosts"
        let (node, link) = try await start(17961)
        defer { link.stop() }
        link.join(try await read(directory, "offer"))
        try await wait("code") { if case .confirming = link.stage { true } else { !link.stage.isRunning } }
        guard case .confirming(let code) = link.stage else {
            Issue.record("stage \(link.stage)")
            return
        }
        link.confirm(true)
        try Data(code.utf8).write(to: file(directory, "code"), options: .atomic)
        try await wait("paired") { !link.stage.isRunning }
        #expect(link.stage == .done(label: "Kotlin"))
        try await wait("kotlin item") { await node.titles() == ["Kotlin kaydı"] }
        guard case .login(let login) = await node.session.snapshot().items[0].content else { return }
        #expect(login.username == "ü" && login.password == "p\"q")
        let folder = try #require(await node.session.snapshot().folders.first)
        #expect(folder.name == "Kotlin klasörü" && folder.icon == "bank")
        node.clock.advance(1000)
        _ = try await node.session.apply(.update(id: folder.id, name: "Swift adı", icon: "work"))
        _ = try await node.add("Swift kaydı")
        try await wait("rotation from kotlin") {
            if await node.session.keyGeneration == 0 { await link.syncNow() }
            return FileManager.default.fileExists(atPath: file(directory, "rotated").path)
        }
        #expect(await node.session.keyGeneration == 1)
        node.clock.advance(1000)
        _ = try await node.add("Swift ikinci")
        try await wait("kotlin done") {
            await link.syncNow()
            return FileManager.default.fileExists(atPath: file(directory, "kotlin-done").path)
        }
        #expect(await node.titles() == ["Kotlin kaydı", "Swift ikinci", "Swift kaydı", "Yeni anahtar"])
        try Data("1".utf8).write(to: file(directory, "swift-done"))
    }

    @Test func hostsAKotlinDevice() async throws {
        let directory = "swift-hosts"
        let (node, link) = try await start(17981)
        defer { link.stop() }
        _ = try await node.add("Swift kaydı")
        _ = try await node.session.apply(.create(name: "Swift klasörü", icon: "work"))
        link.hostPairing()
        try await wait("offer") { if case .showing = link.stage { true } else { false } }
        guard case .showing(let offer, _) = link.stage else { return }
        try Data(offer.utf8).write(to: file(directory, "offer"), options: .atomic)
        let code = try await read(directory, "code")
        try await wait("prompt") { if case .enteringCode = link.stage { true } else { false } }
        link.submit(code: code)
        try await wait("paired") { !link.stage.isRunning }
        #expect(link.stage == .done(label: "Kotlin"))
        try await wait("kotlin item") {
            await link.syncNow()
            return await node.titles() == ["Kotlin kaydı", "Swift kaydı"]
        }
        #expect(try await node.session.rotateDataKey())
        node.clock.advance(1000)
        _ = try await node.add("Swift ikinci")
        try await wait("kotlin done") {
            await link.syncNow()
            return FileManager.default.fileExists(atPath: file(directory, "kotlin-done").path)
        }
        #expect(await node.titles() == ["Kotlin kaydı", "Swift ikinci", "Swift kaydı"])
        #expect(await node.session.snapshot().folders.isEmpty)
        try Data("1".utf8).write(to: file(directory, "swift-done"))
    }

    @Test(arguments: [true, false])
    func crossesDialsWithAKotlinDevice(isLower: Bool) async throws {
        let directory = isLower ? "crossing-lower" : "crossing-higher"
        let shown = try #require(PairingOffer(code: try await read(directory, "offer")))
        let clock = TestClock(1_766_700_000_000)
        var node = try await Node("Swift", clock: clock)
        while try await (node.session.deviceId() < shown.deviceId) != isLower { node = try await Node("Swift", clock: clock) }
        let session = node.session
        let rounds = CrossingRounds()
        let listener = try #require(await LanListener.start(from: 17931) { link in
            guard let crossing = await rounds.current else { return }
            let incoming = HeldIncoming(link, crossing)
            guard let first = try? await incoming.receive() else { return }
            await rounds.finish(await session.synchronize(incoming, first: first, addresses: []))
        })
        defer { listener.stop() }

        let own = LanAddress(host: "127.0.0.1", port: listener.port)
        let peer = try #require(shown.lanAddress.flatMap(LanAddress.init))
        let link = try #require(await LanLink.connect(peer))
        try await link.send(PairingWire.hello)
        let offer = try await session.pairingOffer(vaultId: shown.vaultId, address: own.text)
        let codeFile = file(directory, "code")
        let outcome = await session.joinPairing(link, host: shown, offer: offer) { code in
            (try? Data(code.utf8).write(to: codeFile, options: .atomic)) != nil
        }
        await link.close()
        #expect(outcome == .paired(label: "Kotlin"))
        _ = try await read(directory, "paired")

        for round in 1...3 {
            clock.advance(100_000)
            _ = try await node.add("Swift \(round)")
            let crossing = Crossing()
            await rounds.begin(crossing)
            try Data("1".utf8).write(to: file(directory, "go-\(round)"), options: .atomic)
            let dialled = CrossingLink(try #require(await LanLink.connect(peer)), .first, crossing)
            let completed = await session.synchronize(dialled, peer: shown.deviceId, addresses: [own])
            await dialled.close()
            let served = await rounds.outcome()
            #expect(completed || served)
            _ = try await read(directory, "done-\(round)")
            #expect(await node.titles() == ((1...round).map { "Kotlin \($0)" } + (1...round).map { "Swift \($0)" }))
        }
        try Data("1".utf8).write(to: file(directory, "swift-done"))
    }
}
