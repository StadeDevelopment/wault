import Foundation
import StadeCrypto
import StadeTor

struct OnionPeer: Equatable, Sendable {
    static let scheme = "tor://"
    static let defaultPort: UInt16 = 7901
    private static let suffix = ".onion"

    let label: String
    let port: UInt16

    var text: String { "\(Self.scheme)\(label)\(Self.suffix):\(port)" }

    init(label: String, port: UInt16 = defaultPort) {
        self.label = label
        self.port = port
    }

    init?(_ text: String) {
        let text = KotlinText.trimmed(text).lowercased()
        guard text.hasPrefix(Self.scheme) else { return nil }
        let parts = text.dropFirst(Self.scheme.count).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].hasSuffix(Self.suffix), let port = UInt16(parts[1]), port > 0 else { return nil }
        let label = String(parts[0].dropLast(Self.suffix.count))
        guard OnionAddress.publicKey(label: label) != nil else { return nil }
        self.init(label: label, port: port)
    }
}

protocol OnionNetwork: Sendable {
    func start(_ key: OnionServiceKey, _ serve: @escaping @Sendable (any SyncConnection) async -> Void) async
    func waitUntilPublished() async -> Bool
    func connect(_ peer: OnionPeer) async -> (any SyncConnection)?
    func suspend() async
    func resume() async
    func stop() async
    func erase() async -> Bool
}

final class OnionLink: SyncConnection {
    let remoteHost: String? = nil
    private let connection: TorConnection

    init(_ connection: TorConnection) { self.connection = connection }

    func send(_ frame: Data) async throws { try await connection.send(frame) }
    func receive() async throws -> Data? { await connection.receive() }
    func linkBinding() async throws -> Data? { nil }
    func close() { connection.close() }
}

actor TorNetwork: OnionNetwork {
    private static let maximumFrame = 8 * 1024 * 1024
    private static let connectionLimit = 8
    private static let publicationLimit = Duration.seconds(120)

    private let directory: URL
    private let runtime: TorRuntime
    private var key: OnionServiceKey?
    private var accepting: Task<Void, Never>?
    private var active = 0

    init(directory: URL) {
        self.directory = directory
        var policy = TorPolicy()
        policy.dialBudget = .seconds(90)
        runtime = TorRuntime(directory: directory, policy: policy)
    }

    func start(_ key: OnionServiceKey, _ serve: @escaping @Sendable (any SyncConnection) async -> Void) async {
        guard self.key == nil else {
            key.erase()
            return
        }
        self.key = key
        await runtime.start()
        guard let service = try? await runtime.host(key, port: OnionPeer.defaultPort, maximumFrame: Self.maximumFrame) else {
            await stop()
            return
        }
        accepting = Task {
            for await connection in service.connections { accept(connection, serve) }
        }
    }

    func waitUntilPublished() async -> Bool {
        guard let key else { return false }
        return await runtime.waitUntilPublished(key.label, limit: Self.publicationLimit)
    }

    func connect(_ peer: OnionPeer) async -> (any SyncConnection)? {
        guard let connection = try? await runtime.connect(to: peer.label, port: peer.port, maximumFrame: Self.maximumFrame)
        else { return nil }
        return OnionLink(connection)
    }

    func suspend() async { await runtime.suspend() }
    func resume() async { await runtime.resume() }

    func stop() async {
        accepting?.cancel()
        accepting = nil
        await runtime.stop()
        key?.erase()
        key = nil
    }

    func erase() async -> Bool {
        await stop()
        guard FileManager.default.fileExists(atPath: directory.path) else { return true }
        return (try? FileManager.default.removeItem(at: directory)) != nil
    }

    private func accept(_ connection: TorConnection, _ serve: @escaping @Sendable (any SyncConnection) async -> Void) {
        guard active < Self.connectionLimit else {
            connection.close()
            return
        }
        active += 1
        Task {
            await serve(OnionLink(connection))
            connection.close()
            active -= 1
        }
    }
}
