import Foundation
import Observation
import StadeCrypto
import StadeSecurity
import StadeStorage
import StadeUI
import SwiftUI
import UIKit
import WaultKit

@MainActor
@Observable
final class AppModel {
    enum Stage: Equatable {
        case loading
        case onboarding
        case recoveryKey(String)
        case locked
        case unlocked
        case unreadable
        case unavailable
    }

    enum UnlockMessage: Equatable {
        case wrongPassword(remaining: Int)
        case wrongRecoveryKey
        case biometricInvalidated
        case failed
    }

    enum BiometricChange: Equatable {
        case enabled
        case cancelled
        case wrongPassword
        case failed
    }

    enum PasswordChange: Equatable {
        case changed
        case wrongCurrent
        case matchesDuress
        case matchesMaster
        case failed
    }

    static let clipboardSeconds: TimeInterval = 30

    private(set) var stage = Stage.loading
    private(set) var snapshot = VaultSnapshot()
    private(set) var settings = VaultSettings()
    private(set) var devices: [PairedDevice] = []
    private(set) var canJoinVault = false
    private(set) var busy = false
    private(set) var unlockMessage: UnlockMessage?
    private(set) var lockoutUntil: Date?
    private(set) var suggestsBiometrics = false
    private(set) var copies = 0
    var showsFailure = false
    var promptsPasswordReset = false
    var showsDuressRemoval = false
    var wipeFailure: TextKey?
    var finishedSplash = false
    var playedBarIntro = false
    private(set) var tab = HomeTab.vault
    private(set) var movesForward = true
    var path: [Route] = [] {
        didSet {
            guard oldValue.contains(.pair(joining: true)), !path.contains(.pair(joining: true)) else { return }
            finishJoining()
        }
    }
    var filter: VaultFilter?
    var holdsEdits = false
    var pendingLeave: (() -> Void)?

    var language: StadeLanguage {
        didSet {
            preferences.language = language
            strings = WaultResources.localizer(language)
        }
    }
    var theme: AppTheme { didSet { preferences.theme = theme } }
    private(set) var strings: Localizer

    let deviceLink: DeviceLink
    @ObservationIgnored let shield: PrivacyShield
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let biometrics: any BiometricVault
    @ObservationIgnored private let directory: @Sendable () throws -> URL
    @ObservationIgnored private var session: VaultSession?
    @ObservationIgnored private var appLock: AppLock
    @ObservationIgnored private var started = false
    @ObservationIgnored private var watcher: Task<Void, Never>?

    init(
        directory: @escaping @Sendable () throws -> URL = VaultLocation.resolve,
        biometrics: (any BiometricVault)? = nil,
        defaults: UserDefaults = .standard,
        clock: LockClock = .system,
        deviceLink: DeviceLink? = nil
    ) {
        self.directory = directory
        self.biometrics = biometrics ?? KeychainBiometricVault(namespace: AppIdentity.keychain, account: AppIdentity.biometricAccount)
        preferences = Preferences(defaults: defaults)
        language = preferences.language
        theme = preferences.theme
        strings = WaultResources.localizer(preferences.language)
        appLock = AppLock(timeout: .immediately, clock: clock)
        shield = PrivacyShield { StadePrivacyCover(mark: WaultMark.shape) }
        self.deviceLink = deviceLink ?? DeviceLink(torDirectory: VaultLocation.tor)
        self.deviceLink.onChange = { [weak self] in await self?.refresh() }
    }

    var isUnlocked: Bool { stage == .unlocked }

    func start() async {
        guard !started else { return }
        started = true
        while !UIApplication.shared.isProtectedDataAvailable {
            for await _ in NotificationCenter.default
                .notifications(named: UIApplication.protectedDataDidBecomeAvailableNotification).map({ _ in () }) { break }
        }
        await open()
    }

    func open() async {
        stage = .loading
        let directory = directory
        let label = UIDevice.current.model
        let opened = await Task.detached { try? VaultSession(directory: directory(), deviceLabel: label) }.value
        guard let opened else {
            stage = .unavailable
            return
        }
        session = opened
        settings = await opened.settings
        appLock.timeout = settings.timeout
        switch await opened.presence {
        case .absent:
            _ = biometrics.clear()
            stage = .onboarding
        case .unreadable:
            stage = .unreadable
        case .present:
            await showLockScreen(suggestingBiometrics: true)
        }
    }

    func select(_ next: HomeTab) {
        leave { [self] in
            guard next != tab else {
                filter = nil
                path = []
                return
            }
            movesForward = next.rawValue > tab.rawValue
            Task {
                withAnimation(.timingCurve(0.05, 0.7, 0.1, 1, duration: 0.3)) {
                    tab = next
                    path = []
                }
            }
        }
    }

    func open(_ route: Route) {
        leave { [self] in path = [route] }
    }

    func push(_ route: Route) { path.append(route) }

    func back() {
        leave { [self] in _ = path.popLast() }
    }

    func showVault() {
        path = []
        filter = nil
        if tab != .vault { select(.vault) }
    }

    func finishEditing(_ id: String) {
        holdsEdits = false
        if case .item(id)? = path.dropLast().last { path.removeLast() } else { path = [.item(id)] }
    }

    private func leave(_ action: @escaping () -> Void) {
        if holdsEdits { pendingLeave = action } else { action() }
    }

    func create(_ password: String, joining: Bool = false) async {
        guard let session, stage == .onboarding, let ticket = appLock.beginUnlock() else { return }
        busy = true
        defer { busy = false }
        do {
            let outcome = try await session.create(password)
            guard appLock.finishUnlock(ticket, succeeded: true) else {
                await session.lock()
                await showLockScreen(suggestingBiometrics: false)
                return
            }
            await refresh()
            watchForIdle()
            guard !joining else {
                await deviceLink.start(session)
                guard appLock.phase == .unlocked else { return }
                path = [.pair(joining: true)]
                stage = .unlocked
                return
            }
            stage = .recoveryKey(outcome.recoveryKey)
        } catch {
            _ = appLock.finishUnlock(ticket, succeeded: false)
            showsFailure = true
        }
    }

    func finishRecoveryKey() {
        guard case .recoveryKey = stage else { return }
        recoveryKeyShown()
        stage = .unlocked
        startSync()
    }

    func recoveryKeyShown() {
        guard let session, case .recoveryKey = stage else { return }
        Task { try? await session.recoveryKeyShown() }
    }

    private func finishJoining() {
        guard let session, stage == .unlocked, appLock.phase == .unlocked else { return }
        stage = .loading
        Task {
            let recoveryKey: String?
            do {
                recoveryKey = try await session.pendingRecoveryKey()
            } catch {
                appLock.lock()
                recoveryKey = nil
            }
            guard appLock.phase == .unlocked else {
                lock(suggestingBiometrics: false)
                await showLockScreen(suggestingBiometrics: false)
                return
            }
            stage = recoveryKey.map(Stage.recoveryKey) ?? .unlocked
        }
    }

    func unlock(_ password: String) async {
        await attempt({ try await $0.unlock(password) }, wrong: { .wrongPassword(remaining: $0) })
    }

    func unlockWithRecoveryKey(_ key: String) async {
        await attempt({ try await $0.unlockWithRecoveryKey(key) }, wrong: { _ in .wrongRecoveryKey })
    }

    func unlockWithBiometrics() async {
        guard stage == .locked, !busy, canUseBiometrics else { return }
        suggestsBiometrics = false
        busy = true
        let outcome = await shield.suspended { await biometrics.retrieve(reason: strings(.biometricPromptSubtitle)) }
        busy = false
        switch outcome {
        case .success(let secret):
            guard let password = try? secret.withData({ String(decoding: $0, as: UTF8.self) }) else { return }
            await attempt({ try await $0.unlock(password) }, wrong: { [weak self] _ in
                self?.forgetBiometrics()
                return .biometricInvalidated
            })
        case .invalidated:
            forgetBiometrics()
            unlockMessage = .biometricInvalidated
        case .cancelled, .failed, .unavailable:
            break
        }
    }

    var biometricAvailability: BiometricAvailability { biometrics.availability() }

    var canUseBiometrics: Bool {
        guard settings.biometricUnlock, case .ready = biometrics.availability() else { return false }
        return true
    }

    func enableBiometrics(password: String) async -> BiometricChange {
        guard let session, isUnlocked else { return .failed }
        switch try? await session.verify(password) {
        case .success: break
        case .wrong, .lockedOut:
            await relockIfNeeded()
            return .wrongPassword
        case .duress:
            await open()
            return .failed
        default: return .failed
        }
        var bytes = Data(password.utf8)
        let secret = SecretBytes(consuming: &bytes)
        defer { secret.erase() }
        switch await shield.suspended({ await biometrics.enroll(secret, reason: strings(.biometricEnrollSubtitle)) }) {
        case .enrolled:
            let saved = await perform { try await $0.setBiometricUnlock(true) } != nil
            if !saved { _ = biometrics.clear() }
            return saved ? .enabled : .failed
        case .cancelled: return .cancelled
        case .unavailable, .failed: return .failed
        }
    }

    func disableBiometrics() async {
        _ = biometrics.clear()
        await perform { try await $0.setBiometricUnlock(false) }
    }

    func changeMasterPassword(current: String, new: String) async -> PasswordChange {
        let outcome = await perform { session -> PasswordChange in
            if try await session.matchesDuressPassword(new) { return .matchesDuress }
            return try await session.changeMasterPassword(current: current, new: new) ? .changed : .wrongCurrent
        } ?? .failed
        if outcome == .changed, settings.biometricUnlock { await disableBiometrics() }
        return outcome
    }

    func resetMasterPassword(_ new: String) async -> PasswordChange {
        switch await perform({ try await $0.resetMasterPassword(new) }) {
        case .changed:
            if settings.biometricUnlock { await disableBiometrics() }
            return .changed
        case .matchesDuressPassword: return .matchesDuress
        case .unavailable, nil: return .failed
        }
    }

    func setDuressPassword(_ password: String) async -> PasswordChange {
        switch await perform({ try await $0.setDuressPassword(password) }) {
        case .saved: .changed
        case .matchesMasterPassword: .matchesMaster
        case nil: .failed
        }
    }

    func removeDuressPassword() async {
        await perform { try await $0.removeDuressPassword() }
    }

    func setAddress(_ address: LanAddress, of device: PairedDevice) async -> Bool {
        guard await perform({ try await $0.setAddress(address, of: device.id); return true }) == true else { return false }
        syncInBackground()
        return true
    }

    func revoke(_ device: PairedDevice) async -> DeviceRevocation? {
        let outcome = await perform { try await $0.revokeDevice(device.id) }
        if outcome == .revoked { syncInBackground() }
        return outcome
    }

    func setSyncsDevices(_ enabled: Bool) async {
        await perform { try await $0.setSyncsDevices(enabled) }
        await deviceLink.applySettings()
    }

    func setUsesLocalNetwork(_ enabled: Bool) async {
        await perform { try await $0.setUsesLocalNetwork(enabled) }
        await deviceLink.applySettings()
    }

    func lockNow() {
        lock(suggestingBiometrics: false)
    }

    func enterBackground() {
        guard appLock.enterBackground() != .lock else { return lock(suggestingBiometrics: true) }
        deviceLink.suspend()
        let task = UIApplication.shared.beginBackgroundTask()
        Task {
            await deviceLink.settled()
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    func enterForeground() {
        guard appLock.enterForeground() != .lock else { return lock(suggestingBiometrics: true) }
        deviceLink.resume()
    }

    func recordActivity() {
        appLock.recordActivity()
    }

    func copy(_ value: String, sensitive: Bool = true) {
        SensitivePasteboard.copy(value, expiresAfter: sensitive && settings.clearsClipboard ? Self.clipboardSeconds : nil)
        copies += 1
    }

    @discardableResult
    func perform<Value: Sendable>(_ operation: @Sendable (VaultSession) async throws -> Value) async -> Value? {
        guard let session, appLock.phase == .unlocked else { return nil }
        do {
            let value = try await operation(session)
            await refresh()
            return value
        } catch {
            if appLock.phase == .unlocked { showsFailure = true }
            return nil
        }
    }

    func wipe() async -> Bool {
        guard let session, isUnlocked else { return false }
        _ = biometrics.clear()
        let report = await session.wipe()
        lock(suggestingBiometrics: false)
        let removedNetworkState = await deviceLink.eraseNetworkState()
        await open()
        if !report.succeeded || !removedNetworkState { wipeFailure = report.keyMaterial.inaccessible ? .settingsWipeResidueFailed : .settingsWipeKeyFailed }
        return report.succeeded && removedNetworkState
    }

    private func startSync() {
        guard let session else { return }
        Task {
            guard stage == .unlocked else { return }
            await deviceLink.start(session)
        }
    }

    private func syncInBackground() {
        Task { await deviceLink.syncNow() }
    }

    private func refresh() async {
        guard let session else { return }
        let snapshot = await session.snapshot()
        let settings = await session.settings
        let devices = (try? await session.pairedDevices()) ?? []
        let canJoinVault = (try? await session.canJoinVault()) ?? false
        guard appLock.phase == .unlocked else { return }
        self.devices = devices
        self.canJoinVault = canJoinVault
        self.snapshot = snapshot
        self.settings = settings
        appLock.timeout = settings.timeout
    }

    private func attempt(
        _ operation: (VaultSession) async throws -> UnlockOutcome,
        wrong: (Int) -> UnlockMessage
    ) async {
        guard let session, stage == .locked, let ticket = appLock.beginUnlock() else { return }
        busy = true
        unlockMessage = nil
        defer { busy = false }
        let outcome = (try? await operation(session)) ?? .failure(.unreadableMetadata)
        let accepted = appLock.finishUnlock(ticket, succeeded: outcome == .success)
        switch outcome {
        case .success:
            guard accepted else {
                await session.lock()
                return
            }
            lockoutUntil = nil
            let recoveryKey: String?
            do {
                recoveryKey = try await session.pendingRecoveryKey()
            } catch {
                lock(suggestingBiometrics: false)
                unlockMessage = .failed
                return
            }
            await refresh()
            guard appLock.phase == .unlocked else { return }
            stage = recoveryKey.map(Stage.recoveryKey) ?? .unlocked
            promptsPasswordReset = settings.needsNewMasterPassword
            showsDuressRemoval = await session.takeDuressRemovalNotice()
            watchForIdle()
            startSync()
        case .wrong(let remaining): unlockMessage = wrong(remaining)
        case .lockedOut(let until): lockoutUntil = Date(timeIntervalSince1970: Double(until) / 1000)
        case .duress, .notInitialized: await open()
        case .failure: unlockMessage = .failed
        }
    }

    private func forgetBiometrics() {
        _ = biometrics.clear()
        settings.biometricUnlock = false
        if let session { Task { try? await session.setBiometricUnlock(false) } }
    }

    private func relockIfNeeded() async {
        guard let session, await session.lockoutUntilMillis > Int64(Date().timeIntervalSince1970 * 1000) else { return }
        lock(suggestingBiometrics: false)
    }

    private func lock(suggestingBiometrics: Bool) {
        appLock.lock()
        watcher?.cancel()
        deviceLink.stop()
        snapshot = VaultSnapshot()
        devices = []
        canJoinVault = false
        showsFailure = false
        promptsPasswordReset = false
        showsDuressRemoval = false
        tab = .vault
        path = []
        filter = nil
        holdsEdits = false
        pendingLeave = nil
        playedBarIntro = false
        guard let session else { return }
        let task = UIApplication.shared.beginBackgroundTask()
        Task {
            await session.lock()
            await deviceLink.settled()
            UIApplication.shared.endBackgroundTask(task)
        }
        switch stage {
        case .unlocked, .recoveryKey:
            stage = .locked
            Task { await showLockScreen(suggestingBiometrics: suggestingBiometrics) }
        default: break
        }
    }

    private func showLockScreen(suggestingBiometrics: Bool) async {
        guard let session else { return }
        let until = await session.lockoutUntilMillis
        lockoutUntil = until > 0 ? Date(timeIntervalSince1970: Double(until) / 1000) : nil
        unlockMessage = nil
        suggestsBiometrics = suggestingBiometrics && canUseBiometrics
        stage = .locked
    }

    private func watchForIdle() {
        watcher?.cancel()
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                if self.appLock.evaluate() == .lock { self.lock(suggestingBiometrics: false) }
            }
        }
    }
}

extension VaultSettings {
    var timeout: AutoLockTimeout {
        switch autoLockSeconds {
        case 0: .immediately
        case ..<0: .never
        default: .after(seconds: autoLockSeconds)
        }
    }
}
