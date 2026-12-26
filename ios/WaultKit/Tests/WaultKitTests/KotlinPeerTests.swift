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
}
