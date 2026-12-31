import Foundation
import Observation

public enum PairingStage: Equatable, Sendable {
    case idle
    case preparing
    case showing(code: String, address: String?)
    case connecting
    case confirming(code: String)
    case enteringCode(attemptsLeft: Int, rejected: Bool)
    case working
    case done(label: String)
    case failed(PairingFailure)

    public var isRunning: Bool {
        switch self {
        case .idle, .done, .failed: false
        default: true
        }
    }
}

public enum SyncPhase: Equatable, Sendable {
    case syncing
    case succeeded
    case noAddress
    case unreachable
    case rejected
}

@MainActor
@Observable
public final class DeviceLink {
    private static let interval = 120.0
    private static let greetingSeconds = 20.0
    private static let idleSeconds = 60.0
    private static let legacySync = Data("WAULT/1 ".utf8)

    public private(set) var stage = PairingStage.idle
    public private(set) var phases: [String: SyncPhase] = [:]

    @ObservationIgnored public var onChange: @MainActor () async -> Void = {}
    @ObservationIgnored private let localAddresses: @Sendable (UInt16) -> [LanAddress]
    @ObservationIgnored private let firstPort: UInt16
    @ObservationIgnored private var session: VaultSession?
    @ObservationIgnored private var listener: LanListener?
    @ObservationIgnored private var opening: Task<LanListener?, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var syncs = true
    @ObservationIgnored private var usesLocalNetwork = true
    @ObservationIgnored private var hosted: PairingOffer?
    @ObservationIgnored private var link: (any SyncConnection)?
    @ObservationIgnored private let onion: (any OnionNetwork)?
    @ObservationIgnored private var ownOnion: OnionPeer?
    @ObservationIgnored private var onionWork: Task<Void, Never>?
    @ObservationIgnored private var idle: Task<Void, Never>?
    @ObservationIgnored private var pendingAnswer: CheckedContinuation<String?, Never>?

    public convenience init(torDirectory: URL? = nil) {
        self.init(firstPort: LanAddress.defaultPort, localAddresses: LanAddress.local, onion: torDirectory.map(TorNetwork.init))
    }

    init(
        firstPort: UInt16, localAddresses: @escaping @Sendable (UInt16) -> [LanAddress], onion: (any OnionNetwork)? = nil
    ) {
        self.onion = onion
        self.firstPort = firstPort
        self.localAddresses = localAddresses
    }

    public static func looksLikeCode(_ text: String) -> Bool { PairingOffer(code: text) != nil || PairingOffer.isLegacy(text) }

    public func start(_ session: VaultSession) async {
        stop()
        self.session = session
        await readSettings()
        await listenIfPaired()
    }

    public func applySettings() async {
        await readSettings()
        if !syncs {
            timer?.cancel()
            timer = nil
            phases = [:]
        }
        let open = listener
        if !syncs && !stage.isRunning || !usesLocalNetwork { closeListener() }
        if !syncs && !stage.isRunning { closeOnion() }
        if listener == nil { await open?.waitUntilClosed() }
        await listenIfPaired()
    }

    public func stop() {
        cancelPairing()
        timer?.cancel()
        timer = nil
        idle?.cancel()
        closeListener()
        closeOnion()
        session = nil
        phases = [:]
    }

    public func suspend() {
        guard ownOnion != nil else { return }
        enqueue { await $0.suspend() }
    }

    public func resume() {
        guard ownOnion != nil else { return }
        enqueue { await $0.resume() }
    }

    public func settled() async { await onionWork?.value }

    public func eraseNetworkState() async -> Bool {
        await settled()
        return await onion?.erase() ?? true
    }

    public func syncNow() async {
        guard syncs, let devices = try? await session?.pairedDevices().filter({ !$0.revoked }) else { return }
        await withTaskGroup(of: Void.self) { group in
            for device in devices { group.addTask { await self.synchronize(device) } }
        }
        await onChange()
    }

    public func hostPairing() {
        begin { token in
            await self.openOnion()
            let address = await self.openListener() == nil ? nil : self.addresses().first
            if address == nil, await self.onionIsPublished() == false {
                self.finish(token, .failed(.noNetwork))
                return
            }
            guard let offer = try? await self.session?.pairingOffer(address: address?.text, onion: self.ownOnion?.text),
                  self.generation == token
            else {
                self.finish(token, .failed(.interrupted))
                return
            }
            self.hosted = offer
            self.stage = .showing(code: offer.code, address: address?.text)
        }
    }

    public func join(_ code: String, at override: LanAddress? = nil) {
        begin { token in
            guard let host = PairingOffer(code: code) else {
                self.finish(token, .failed(PairingOffer.isLegacy(code) ? .updateRequired : .unrecognisedCode))
                return
            }
            let address = self.usesLocalNetwork ? override ?? host.lanAddress.flatMap(LanAddress.init) : nil
            let peer = host.onionAddress.flatMap(OnionPeer.init)
            guard address != nil || peer != nil else {
                self.finish(token, .failed(.unreachable))
                return
            }
            await self.openOnion()
            await self.openListener()
            guard let session = self.session,
                  let offer = try? await session.pairingOffer(vaultId: host.vaultId, address: self.addresses().first?.text, onion: self.ownOnion?.text)
            else {
                self.finish(token, .failed(.interrupted))
                return
            }
            guard let link = await self.greet(address, peer) else {
                self.finish(token, .failed(.unreachable))
                return
            }
            guard self.generation == token else {
                await link.close()
                return
            }
            self.link = link
            let outcome = await session.joinPairing(link, host: host, offer: offer) { code in
                await self.answer(token, .confirming(code: code)) != nil
            }
            await link.close()
            await self.conclude(token, outcome)
        }
    }

    public func confirm(_ accepted: Bool) { resolve(accepted ? "" : nil) }

    public func submit(code: String) { resolve(code) }

    public func cancelPairing() {
        generation += 1
        attempt?.cancel()
        attempt = nil
        hosted = nil
        resolve(nil)
        if let link { Task { await link.close() } }
        link = nil
        stage = .idle
        closeWhenIdle()
    }

    private func greet(_ address: LanAddress?, _ peer: OnionPeer?) async -> (any SyncConnection)? {
        if let address, let link = await LanLink.connect(address) {
            if (try? await link.send(PairingWire.hello)) != nil { return link }
            await link.close()
        }
        await settled()
        guard !Task.isCancelled, let peer, let link = await onion?.connect(peer) else { return nil }
        if (try? await link.send(PairingWire.hello)) != nil { return link }
        await link.close()
        return nil
    }

    private func onionIsPublished() async -> Bool {
        guard let onion, ownOnion != nil else { return false }
        await settled()
        return await onion.waitUntilPublished()
    }

    private func openOnion() async {
        guard onion != nil, ownOnion == nil, let owner = session, let key = try? await owner.onionServiceKey() else { return }
        guard session === owner, ownOnion == nil else {
            key.erase()
            return
        }
        ownOnion = OnionPeer(label: key.label)
        let serve: @Sendable (any SyncConnection) async -> Void = { [weak self] link in await self?.serve(link) }
        enqueue { await $0.start(key, serve) }
    }

    private func closeOnion() {
        guard ownOnion != nil else { return }
        ownOnion = nil
        enqueue { await $0.stop() }
    }

    private func closeWhenIdle() {
        idle?.cancel()
        guard ownOnion != nil, timer == nil else { return }
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.idleSeconds))
            guard !Task.isCancelled, let self, self.timer == nil, !self.stage.isRunning else { return }
            self.closeOnion()
        }
    }

    private func enqueue(_ work: @escaping @Sendable (any OnionNetwork) async -> Void) {
        guard let onion else { return }
        let previous = onionWork
        onionWork = Task {
            await previous?.value
            await work(onion)
        }
    }

    private func begin(_ body: @escaping @MainActor (Int) async -> Void) {
        cancelPairing()
        stage = .preparing
        let token = generation
        attempt = Task { await body(token) }
    }

    private func finish(_ token: Int, _ result: PairingStage) {
        guard token == generation else { return }
        cancelPairing()
        stage = result
    }

    private func conclude(_ token: Int, _ outcome: PairingOutcome) async {
        if case .paired = outcome { await onChange() }
        switch outcome {
        case .paired(let label):
            finish(token, .done(label: label))
            await listenIfPaired()
        case .failed(let failure): finish(token, .failed(failure))
        }
    }

    private func answer(_ token: Int, _ question: PairingStage) async -> String? {
        guard token == generation else { return nil }
        stage = question
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                resolve(nil)
                if Task.isCancelled { continuation.resume(returning: nil) } else { pendingAnswer = continuation }
            }
        } onCancel: {
            Task { @MainActor in
                if token == self.generation { self.resolve(nil) }
            }
        }
    }

    private func resolve(_ answer: String?) {
        guard let pending = pendingAnswer else { return }
        pendingAnswer = nil
        if answer != nil { stage = .working }
        pending.resume(returning: answer)
    }

    private func addresses() -> [LanAddress] { listener.map { localAddresses($0.port) } ?? [] }

    private func readSettings() async {
        guard let settings = await session?.settings else { return }
        syncs = settings.syncsDevices
        usesLocalNetwork = settings.usesLocalNetwork
    }

    private func closeListener() {
        opening?.cancel()
        opening = nil
        listener?.stop()
        listener = nil
    }

    private func listenIfPaired() async {
        guard syncs, timer == nil, let devices = try? await session?.pairedDevices(), devices.contains(where: { !$0.revoked }) else { return }
        await openOnion()
        await openListener()
        guard session != nil, timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncNow()
                try? await Task.sleep(for: .seconds(Self.interval))
            }
        }
    }

    @discardableResult private func openListener() async -> LanListener? {
        if let listener { return listener }
        guard usesLocalNetwork, let owner = session else { return nil }
        let serve: @Sendable (LanLink) async -> Void = { [weak self] link in await self?.serve(link) }
        let task = opening ?? Task { [firstPort] in await LanListener.start(from: firstPort, serve) }
        opening = task
        let opened = await task.value
        guard session === owner, usesLocalNetwork else {
            opened?.stop()
            return nil
        }
        opening = nil
        listener = opened
        return opened
    }

    private func serve(_ link: any SyncConnection) async {
        guard let session, let first = (try? await link.receive(within: Self.greetingSeconds)) ?? nil else { return }
        switch first {
        case PairingWire.hello: await host(link, session)
        case PairingWire.legacyHello: try? await link.send(PairingWire.updateRequired)
        case _ where first.starts(with: Self.legacySync): try? await link.send(PairingWire.updateRequired)
        default:
            guard syncs, let peerId = SyncPeerAuth.claimedPeer(first) else { return }
            if await session.synchronize(link, first: first, addresses: addresses(), onion: ownOnion?.text), self.session === session {
                phases[peerId] = .succeeded
                await onChange()
            }
        }
    }

    private func host(_ link: any SyncConnection, _ session: VaultSession) async {
        guard let offer = hosted else { return }
        let token = generation
        let outcome = await session.hostPairing(link, offer: offer) {
            await self.claim(link, token)
        } enterCode: { prompt in
            await self.answer(token, .enteringCode(attemptsLeft: prompt.attemptsLeft, rejected: prompt.previousRejected))
        }
        if self.link === link { await conclude(token, outcome) }
    }

    private func claim(_ link: any SyncConnection, _ token: Int) -> Bool {
        guard token == generation, hosted != nil else { return false }
        hosted = nil
        self.link = link
        stage = .connecting
        return true
    }

    private func synchronize(_ device: PairedDevice) async {
        guard let session, phases[device.id] != .syncing else { return }
        let address = usesLocalNetwork ? device.address.flatMap(LanAddress.init) : nil
        let peer = ownOnion == nil ? nil : device.onion.flatMap(OnionPeer.init)
        guard address != nil || peer != nil else {
            phases[device.id] = .noAddress
            return
        }
        phases[device.id] = .syncing
        var result = SyncPhase.unreachable
        if let address { result = await exchange(with: device, session) { await LanLink.connect(address) } }
        if result != .succeeded, !Task.isCancelled, self.session === session, let peer, let onion {
            await settled()
            let distant = await exchange(with: device, session) { await onion.connect(peer) }
            if distant != .unreachable { result = distant }
        }
        if self.session === session, phases[device.id] != .succeeded { phases[device.id] = result }
    }

    private func exchange(
        with device: PairedDevice, _ session: VaultSession, _ connect: @Sendable () async -> (any SyncConnection)?
    ) async -> SyncPhase {
        var result = SyncPhase.unreachable
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(Int.random(in: 300...1500))) }
            if phases[device.id] == .succeeded { return .succeeded }
            guard !Task.isCancelled, let link = await connect() else { break }
            let completed = await session.synchronize(link, peer: device.id, addresses: addresses(), onion: ownOnion?.text)
            await link.close()
            result = completed ? .succeeded : .rejected
            if completed { break }
        }
        return result
    }
}
