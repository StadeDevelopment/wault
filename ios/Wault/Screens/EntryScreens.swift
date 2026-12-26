import StadeUI
import SwiftUI
import WaultKit

private struct EntryLayout<Content: View>: View {
    @ScaledMetric(relativeTo: .title) private var markSize: CGFloat = 76
    let title: String
    let message: String
    @ViewBuilder let content: Content

    var body: some View {
        Screen {
            VStack(spacing: 16) {
                WaultMark.shape.fill(.primary)
                    .frame(width: min(markSize, 120), height: min(markSize, 120))
                    .padding(.top, 48)
                    .accessibilityHidden(true)
                Text(title).font(StadeFont.headline).accessibilityAddTraits(.isHeader)
                Text(message).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 12) { content }
                    .multilineTextAlignment(.leading)
                    .padding(.top, 16)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
    }
}

struct OnboardingScreen: View {
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var confirmation = ""
    @State private var error: TextKey?

    var body: some View {
        EntryLayout(title: model.strings(.onboardingTitle), message: model.strings(.onboardingBody)) {
            StadeSecretField(
                text: $password, labels: model.secretLabels(.masterPasswordLabel), identifier: "newPassword",
                submitLabel: .next, isInvalid: error == .masterPasswordTooWeak
            )
            if !password.isEmpty { StrengthView(entropyBits: StrengthMeter.evaluate(password).entropyBits) }
            StadeSecretField(
                text: $confirmation, labels: model.secretLabels(.masterPasswordConfirmLabel), identifier: "confirmPassword",
                isInvalid: error == .masterPasswordMismatch, onSubmit: create
            )
            if let error { ErrorText(text: model.strings(error)) }
            Button(action: create) {
                if model.busy { ProgressView().tint(.gray) } else { Text(model.strings(.createVault)) }
            }
            .buttonStyle(StadeFilledButtonStyle())
            .disabled(model.busy || password.isEmpty)
            .accessibilityIdentifier("createVault")
            Text(model.strings(.onboardingJoinHint)).font(StadeFont.bodySmall).foregroundStyle(.secondary)
        }
        .onChange(of: password) { error = nil }
        .onChange(of: confirmation) { error = nil }
    }

    private func create() {
        guard !model.busy else { return }
        if !StrengthMeter.isAcceptableMasterPassword(password) {
            error = .masterPasswordTooWeak
        } else if password != confirmation {
            error = .masterPasswordMismatch
        } else {
            let accepted = password
            Task { await model.create(accepted) }
        }
    }
}

struct RecoveryKeyScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let recoveryKey: String

    var body: some View {
        EntryLayout(title: model.strings(.recoveryKeyTitle), message: model.strings(.recoveryKeyBody)) {
            Text(recoveryKey)
                .font(.title3.monospaced().weight(.medium))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(20)
                .background(palette.surfaceContainer.color, in: RoundedRectangle(cornerRadius: StadeRadius.large))
                .accessibilityLabel(model.strings(.recoveryKeyLabel))
                .accessibilityValue(recoveryKey.map(String.init).joined(separator: " "))
                .accessibilityIdentifier("recoveryKey")
            Button(model.strings(.copy)) { model.copy(recoveryKey) }
                .buttonStyle(StadeFilledButtonStyle(.tonal))
            Button(model.strings(.recoveryKeySaved)) { model.finishRecoveryKey() }
                .buttonStyle(StadeFilledButtonStyle())
                .accessibilityIdentifier("recoverySaved")
        }
    }
}

struct LockScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var password = ""
    @State private var recoveryKey = ""
    @State private var usesRecoveryKey = false

    var body: some View {
        EntryLayout(title: "Wault", message: model.strings(usesRecoveryKey ? .recoveryKeyLabel : .unlockSubtitle)) {
            if usesRecoveryKey {
                FieldText(
                    title: model.strings(.recoveryKeyPlaceholder), text: $recoveryKey,
                    identifier: "recoveryKeyField", capitalization: .characters, multiline: true
                )
            } else {
                StadeSecretField(
                    text: $password, labels: model.secretLabels(.masterPasswordLabel), identifier: "masterPassword",
                    submitLabel: .go, isInvalid: model.unlockMessage != nil, onSubmit: unlock
                )
            }
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let remaining = Int((model.lockoutUntil?.timeIntervalSince(timeline.date) ?? 0).rounded(.up))
                VStack(alignment: .leading, spacing: 12) {
                    if remaining > 0 {
                        ErrorText(text: model.strings(.retryIn, model.strings.remaining(remaining)))
                    } else if let message = model.unlockMessage {
                        ErrorText(text: text(for: message))
                    }
                    Button(action: unlock) {
                        if model.busy { ProgressView().tint(.gray) } else { Text(model.strings(.unlock)) }
                    }
                    .buttonStyle(StadeFilledButtonStyle())
                    .disabled(model.busy || remaining > 0 || (usesRecoveryKey ? recoveryKey : password).isBlank)
                    .accessibilityIdentifier("unlock")
                }
            }
            if model.canUseBiometrics {
                Button { Task { await model.unlockWithBiometrics() } } label: {
                    Label(
                        model.strings(.unlockWith, model.biometricAvailability.name),
                        systemImage: model.biometricAvailability.symbol
                    )
                }
                .buttonStyle(StadeFilledButtonStyle(.tonal))
                .disabled(model.busy)
                .accessibilityIdentifier("biometricUnlock")
            }
            Button(model.strings(usesRecoveryKey ? .masterPasswordLabel : .useRecoveryKey)) {
                usesRecoveryKey.toggle()
                password = ""
                recoveryKey = ""
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityIdentifier("toggleRecovery")
        }
        .task(id: scenePhase) {
            if scenePhase == .active, model.suggestsBiometrics { await model.unlockWithBiometrics() }
        }
    }

    private func unlock() {
        guard !model.busy else { return }
        let secret = usesRecoveryKey ? recoveryKey : password
        guard !secret.isBlank else { return }
        password = ""
        Task {
            if usesRecoveryKey { await model.unlockWithRecoveryKey(secret) } else { await model.unlock(secret) }
        }
    }

    private func text(for message: AppModel.UnlockMessage) -> String {
        switch message {
        case .wrongPassword(let remaining): model.strings(.wrongPasswordRemaining, remaining)
        case .wrongRecoveryKey: model.strings(.wrongRecoveryKey)
        case .biometricInvalidated: model.strings(.biometricInvalidated, model.biometricAvailability.name)
        case .failed: model.strings(.operationFailed)
        }
    }
}

extension AppModel {
    func secretLabels(_ title: TextKey) -> StadeSecretField.Labels {
        .init(title: strings(title), reveal: strings(.revealPassword), hide: strings(.hidePassword))
    }
}
