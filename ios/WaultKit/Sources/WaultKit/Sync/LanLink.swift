import Foundation
import Network
import StadeCrypto

public struct LanAddress: Equatable, Hashable, Sendable {
    static let scheme = "lan://"
    static let defaultPort: UInt16 = 7901

    public let host: String
    public let port: UInt16

    public var text: String { "\(Self.scheme)\(host):\(port)" }

    init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    public init?(_ text: String) {
        var text = KotlinText.trimmed(text)
        if text.lowercased().hasPrefix(Self.scheme) { text.removeFirst(Self.scheme.count) }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2, let host = parts.first.map(String.init), host.split(separator: ".").count == 4,
              let address = IPv4Address(host), address != .any, address != .broadcast, !address.isMulticast
        else { return nil }
        var port = Self.defaultPort
        if parts.count == 2 {
            guard let given = UInt16(parts[1]), given > 0 else { return nil }
            port = given
        }
        self.init(host: host, port: port)
    }

    static func local(port: UInt16) -> [LanAddress] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found = [(name: String, host: String)]()
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let interface = entry?.pointee, let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  interface.ifa_flags & UInt32(IFF_UP) != 0, interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let text = String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            guard isPrivate(text) else { continue }
            found.append((String(cString: interface.ifa_name), text))
        }
        return found.sorted { ($0.name.hasPrefix("en") ? 0 : 1, $0.name) < ($1.name.hasPrefix("en") ? 0 : 1, $1.name) }
            .map { LanAddress(host: $0.host, port: port) }
    }

    private static func isPrivate(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || parts[0] == 192 && parts[1] == 168 || parts[0] == 172 && (16...31).contains(parts[1])
    }
}

enum LanLinkError: Error {
    case negotiationFailed
    case oversizedFrame
}

actor LanLink: SyncConnection {
    private static let maximumFrame = 8 * 1024 * 1024
    private static let chunk = 64 * 1024
    private static let negotiationSeconds = 10.0
    private static let connectSeconds = 8.0

    private let connection: NWConnection
    private var encryption: LinkEncryption?
    private var negotiation: Task<Void, any Error>?

    nonisolated var remoteHost: String? {
        guard case .hostPort(let host, _) = connection.endpoint else { return nil }
        return switch host {
        case .ipv4(let address): "\(address)".components(separatedBy: "%")[0]
        case .ipv6(let address): address.asIPv4.map { "\($0)".components(separatedBy: "%")[0] }
        default: nil
        }
    }

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    static var parameters: NWParameters {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        options.enableKeepalive = true
        let parameters = NWParameters(tls: nil, tcp: options)
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }

    static func connect(_ address: LanAddress) async -> LanLink? {
        guard let port = NWEndpoint.Port(rawValue: address.port), let host = IPv4Address(address.host) else { return nil }
        let connection = NWConnection(host: .ipv4(host), port: port, using: parameters)
        let (states, feed) = AsyncStream.makeStream(of: NWConnection.State.self)
        connection.stateUpdateHandler = { state in
            feed.yield(state)
            if case .cancelled = state { feed.finish() }
        }
        connection.start(queue: queue)
        let deadline = Task {
            try await Task.sleep(for: .seconds(connectSeconds))
            connection.cancel()
        }
        defer { deadline.cancel() }
        return await withTaskCancellationHandler {
            for await state in states {
                switch state {
                case .ready: return LanLink(connection)
                case .waiting(.posix(.ECONNREFUSED)), .failed:
                    connection.cancel()
                    return nil
                default: continue
                }
            }
            return nil
        } onCancel: {
            connection.cancel()
        }
    }

    static func accept(_ connection: NWConnection) -> LanLink {
        connection.start(queue: queue)
        return LanLink(connection)
    }

    private static let queue = DispatchQueue(label: "dev.stade.wault.lan")

    func send(_ frame: Data) async throws {
        try await negotiate()
        guard let sealed = try encryption?.seal(frame) else { throw LanLinkError.negotiationFailed }
        try await write(sealed)
    }

    func receive() async throws -> Data? {
        try await negotiate()
        guard let sealed = await read() else { return nil }
        return encryption?.open(sealed)
    }

    func linkBinding() async throws -> Data? {
        try await negotiate()
        return encryption?.channelBinding
    }

    func close() {
        connection.cancel()
    }

    private func negotiate() async throws {
        if encryption != nil { return }
        let task = negotiation ?? Task { try await exchangeKeys() }
        negotiation = task
        try await task.value
    }

    private func exchangeKeys() async throws {
        let deadline = closing(after: Self.negotiationSeconds)
        defer { deadline.cancel() }
        do {
            let own = try CoreCrypto.generateX25519()
            try await write(LinkEncryption.keyExchangeFrame(own.publicKey))
            guard let frame = await read(), let peer = LinkEncryption.peerKey(in: frame),
                  let negotiated = LinkEncryption(own: own, peer: peer)
            else { throw LanLinkError.negotiationFailed }
            encryption = negotiated
        } catch {
            connection.cancel()
            throw error
        }
    }

    private func write(_ frame: Data) async throws {
        guard frame.count <= Self.maximumFrame else { throw LanLinkError.oversizedFrame }
        let message = PairingWire.bigEndian(frame.count) + frame
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: message, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    private func read() async -> Data? {
        guard let header = await read(4) else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard (1...Self.maximumFrame).contains(length) else { return nil }
        return await read(length)
    }

    private func read(_ count: Int) async -> Data? {
        var buffer = Data()
        while buffer.count < count {
            let limit = min(count - buffer.count, Self.chunk)
            let piece: Data? = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, _, _ in
                    continuation.resume(returning: data)
                }
            }
            guard let piece, !piece.isEmpty else { return nil }
            buffer.append(piece)
        }
        return buffer
    }
}

final class LanListener: Sendable {
    private static let portAttempts: UInt16 = 10
    private static let connectionLimit = 8

    let port: UInt16
    private let listener: NWListener
    private let ended: Task<Void, Never>

    private init(_ listener: NWListener, port: UInt16, states: AsyncStream<NWListener.State>) {
        self.listener = listener
        ended = Task { for await _ in states {} }
        self.port = port
    }

    static func start(from first: UInt16 = LanAddress.defaultPort, _ serve: @escaping @Sendable (LanLink) async -> Void) async -> LanListener? {
        for port in first..<(first + portAttempts) {
            if let listener = await bind(port, serve) { return listener }
            if Task.isCancelled { return nil }
        }
        return nil
    }

    func stop() { listener.cancel() }

    func waitUntilClosed() async { await ended.value }

    private static func bind(_ port: UInt16, _ serve: @escaping @Sendable (LanLink) async -> Void) async -> LanListener? {
        guard let endpoint = NWEndpoint.Port(rawValue: port), let listener = try? NWListener(using: LanLink.parameters, on: endpoint)
        else { return nil }
        listener.newConnectionLimit = connectionLimit
        listener.newConnectionHandler = { connection in
            Task {
                let link = LanLink.accept(connection)
                await serve(link)
                await link.close()
                listener.newConnectionLimit = connectionLimit
            }
        }
        let (states, feed) = AsyncStream.makeStream(of: NWListener.State.self)
        listener.stateUpdateHandler = { state in
            feed.yield(state)
            if case .cancelled = state { feed.finish() }
        }
        listener.start(queue: DispatchQueue(label: "dev.stade.wault.listener"))
        return await withTaskCancellationHandler {
            for await state in states {
                switch state {
                case .ready: return LanListener(listener, port: port, states: states)
                case .failed, .waiting:
                    listener.cancel()
                    return nil
                default: continue
                }
            }
            return nil
        } onCancel: {
            listener.cancel()
        }
    }
}
