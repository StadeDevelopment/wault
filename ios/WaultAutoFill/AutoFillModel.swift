import Foundation
import Observation
import StadeCrypto
import StadeSecurity
import StadeUI
import WaultKit

@MainActor
@Observable
final class AutoFillModel {
    enum Stage: Equatable {
        case opening
        case noVault
        case locked
        case unlocked
    }

    enum Message: Equatable {
        case wrongPassword(remaining: Int)
        case lockedOut(until: Date)
        case failed
    }

    struct Credential: Equatable {
        let user: String
        let password: String
    }

    private(set) var stage = Stage.opening
    private(set) var message: Message?
    private(set) var busy = false
    private(set) var logins: [VaultItem] = []
    let services: [String]
    let strings: Localizer

    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private let biometrics: any BiometricVault
    @ObservationIgnored private var session: VaultSession?
    @ObservationIgnored private var usesBiometrics = false

    init(services: [String], directory: URL?, biometrics: any BiometricVault, language: StadeLanguage = .preferred()) {
        self.services = services
        self.directory = directory
        self.biometrics = biometrics
        strings = WaultResources.localizer(language)
    }

    var matches: [VaultItem] { LoginMatcher.matches(logins, services: services) }

    var canUseBiometrics: Bool {
        guard usesBiometrics, case .ready = biometrics.availability() else { return false }
        return true
    }

    var biometricAvailability: BiometricAvailability { biometrics.availability() }

    func open() async {
        guard let directory, VaultSession.vaultExists(in: directory),
              let opened = await Task.detached(operation: { try? VaultSession(directory: directory, deviceLabel: "") }).value
        else {
            stage = .noVault
            return
        }
        session = opened
        usesBiometrics = await opened.settings.biometricUnlock
        stage = .locked
    }

    func unlock(_ password: String) async {
        guard let session, stage == .locked, !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        switch try? await session.unlock(password) {
        case .success:
            logins = await session.snapshot().items.filter(LoginMatcher.isFillable)
            await session.lock()
            stage = .unlocked
        case .wrong(let remaining): message = .wrongPassword(remaining: remaining)
        case .lockedOut(let until): message = .lockedOut(until: Date(timeIntervalSince1970: Double(until) / 1000))
        case .duress, .notInitialized:
            _ = biometrics.clear()
            stage = .noVault
        case .failure, nil: message = .failed
        }
    }

    func unlockWithBiometrics() async {
        guard stage == .locked, !busy, canUseBiometrics else { return }
        busy = true
        let outcome = await biometrics.retrieve(reason: strings(.biometricPromptSubtitle))
        busy = false
        guard case .success(let secret) = outcome, let password = try? secret.withData({ String(decoding: $0, as: UTF8.self) })
        else { return }
        await unlock(password)
    }

    func credential(for item: VaultItem) -> Credential? {
        guard stage == .unlocked, case .login(let login) = item.content, !login.password.isEmpty else { return nil }
        return Credential(user: login.username, password: login.password)
    }

    func close() async {
        logins = []
        stage = .opening
        try? await session?.close()
        session = nil
    }
}
