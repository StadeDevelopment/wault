import StadeUI
import SwiftUI
import WaultKit

struct OnboardingScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var password = ""
    @State private var confirmation = ""
    @State private var isConfirming = false

    private var isAcceptable: Bool { StrengthMeter.isAcceptableMasterPassword(password) }
    private var canSubmit: Bool { !model.busy && isAcceptable && password == confirmation }

    private var error: TextKey? {
        guard !confirmation.isEmpty, !password.isEmpty else { return nil }
        if !isAcceptable { return .masterPasswordTooWeak }
        return password == confirmation || isConfirming && password.hasPrefix(confirmation) ? nil : .masterPasswordMismatch
    }

    var body: some View {
        Page(inset: 24, width: 480) {
            Text(model.strings(.onboardingTitle)).typography(.titleLarge).accessibilityAddTraits(.isHeader).padding(.top, 56)
            Text(model.strings(.onboardingBody)).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color).padding(.top, 8)
            OutlinedField(
                title: model.strings(.masterPasswordLabel), text: $password, identifier: "newPassword", kind: .secret, submitLabel: .next
            )
            .padding(.top, 24)
            StrengthBar(password: password).padding(.top, 12)
            OutlinedField(
                title: model.strings(.masterPasswordConfirmLabel), text: $confirmation, identifier: "confirmPassword", kind: .secret,
                isInvalid: error == .masterPasswordMismatch
            ) { create() }
            .padding(.top, 8)
            if let error { ErrorText(text: model.strings(error)).padding(.top, 8) }
            Button { create() } label: { Text(model.strings(.createVault)) }
                .buttonStyle(.action(.filled, fills: true))
                .disabled(!canSubmit)
                .accessibilityIdentifier("createVault")
                .padding(.top, 24)
            Button { create(joining: true) } label: { Text(model.strings(.pairJoinAction)) }
                .buttonStyle(.action(.text, fills: true))
                .disabled(!canSubmit)
                .accessibilityIdentifier("joinVault")
                .padding(.top, 8)
            Text(model.strings(.pairJoinBody)).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color).padding(.vertical, 8)
        }
        .disabled(model.busy)
        .onChange(of: password) { isConfirming = false }
        .onChange(of: confirmation) { isConfirming = true }
    }

    private func create(joining: Bool = false) {
        guard canSubmit else { return }
        let accepted = password
        Task { await model.create(accepted, joining: joining) }
    }
}

struct RecoveryKeyScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSceneCaptured) private var isCaptured
    private var isVisible: Bool { scenePhase == .active && !isCaptured && model.finishedSplash }
    let recoveryKey: String

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.strings(.recoveryKeyTitle)).typography(.titleLarge).accessibilityAddTraits(.isHeader)
                    Text(model.strings(.recoveryKeyBody))
                        .typography(.bodyMedium)
                        .foregroundStyle(palette.onSurfaceVariant.color)
                        .padding(.top, 8)
                    Text(recoveryKey)
                        .typography(.titleMedium, design: .monospaced)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(20)
                        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityLabel(model.strings(.recoveryKeyLabel))
                        .accessibilityValue(recoveryKey.spelled)
                        .accessibilityIdentifier("recoveryKey")
                        .padding(.top, 24)
                    Button(model.strings(.copy)) { model.copy(recoveryKey) }
                        .buttonStyle(.action(.text, fills: true))
                        .padding(.top, 12)
                    Button(model.strings(.recoveryKeySaved)) { model.finishRecoveryKey() }
                        .buttonStyle(.action(.filled, fills: true))
                        .accessibilityIdentifier("recoverySaved")
                        .padding(.top, 24)
                }
                .padding(24)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onChange(of: isVisible, initial: true) { _, isVisible in if isVisible { model.recoveryKeyShown() } }
    }
}

struct LockScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var password = ""
    @State private var recoveryKey = ""
    @State private var usesRecoveryKey = false
    @State private var isTyping = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                mark.padding(.top, isTyping ? 16 : 72)
                Text(verbatim: "Wault").typography(.titleLarge).accessibilityAddTraits(.isHeader).padding(.top, 20)
                Text(model.strings(usesRecoveryKey ? .useRecoveryKey : .unlockSubtitle))
                    .typography(.bodyMedium)
                    .foregroundStyle(palette.onSurfaceVariant.color)
                    .padding(.top, 4)
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let remaining = Int((model.lockoutUntil?.timeIntervalSince(timeline.date) ?? 0).rounded(.up))
                    VStack(spacing: 0) {
                        entry(isLockedOut: remaining > 0)
                        if remaining > 0 {
                            ErrorText(text: model.strings(.retryIn, model.strings.remaining(remaining))).padding(.top, 12)
                        } else if let message = model.unlockMessage {
                            ErrorText(text: text(for: message)).padding(.top, 12)
                        }
                    }
                }
                .padding(.top, 28)
                if model.canUseBiometrics { biometrics.padding(.top, 20) }
                Button(model.strings(usesRecoveryKey ? .back : .useRecoveryKey)) {
                    usesRecoveryKey.toggle()
                    password = ""
                    recoveryKey = ""
                }
                .buttonStyle(.action(.text))
                .accessibilityIdentifier("toggleRecovery")
                .padding(.top, model.canUseBiometrics ? 4 : 20)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.bottom, 48)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isTyping)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in isTyping = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in isTyping = false }
        .task(id: scenePhase == .active && model.finishedSplash) {
            if scenePhase == .active, model.finishedSplash, model.suggestsBiometrics { await model.unlockWithBiometrics() }
        }
    }

    private var mark: some View {
        let side: CGFloat = isTyping ? 56 : 104
        return WaultMark.shape
            .fill(palette.onBackground.color)
            .frame(width: side, height: side)
            .background {
                RadialGradient(
                    colors: [palette.onBackground.color.opacity(0.18), .clear], center: .center, startRadius: 0, endRadius: side * 1.05
                )
                .frame(width: side * 2.1, height: side * 2.1)
            }
            .accessibilityHidden(true)
    }

    private func entry(isLockedOut: Bool) -> some View {
        let isBlocked = model.busy || isLockedOut || (usesRecoveryKey ? recoveryKey : password).isBlank
        return HStack(spacing: 6) {
            Group {
                if usesRecoveryKey {
                    OutlinedField(
                        title: model.strings(.recoveryKeyPlaceholder), text: $recoveryKey, identifier: "recoveryKeyField",
                        capitalization: .characters, shape: .fieldLeading, titleIsPlaceholder: true, submitLabel: .go, onSubmit: unlock
                    )
                } else {
                    OutlinedField(
                        title: model.strings(.masterPasswordLabel), text: $password, identifier: "masterPassword", kind: .secret,
                        isInvalid: model.unlockMessage != nil, shape: .fieldLeading, titleIsPlaceholder: true, submitLabel: .go,
                        onSubmit: unlock
                    )
                }
            }
            .disabled(model.busy || isLockedOut)
            Button(action: unlock) {
                Group {
                    if model.busy { ProgressView().tint(palette.onBackground.color) } else { Icon(.arrowForward) }
                }
                .foregroundStyle(isBlocked ? palette.onBackground.color.opacity(0.38) : palette.onPrimary.color)
                .frame(width: 56, height: 56)
                .background(
                    isBlocked ? palette.onBackground.color.opacity(0.12) : palette.primary.color,
                    in: UnevenRoundedRectangle.fieldTrailing
                )
            }
            .buttonStyle(PressScaleStyle(scale: 0.94))
            .disabled(isBlocked)
            .accessibilityLabel(model.strings(.unlock))
            .accessibilityIdentifier("unlock")
        }
    }

    private var biometrics: some View {
        Button { Task { await model.unlockWithBiometrics() } } label: {
            HStack(spacing: 8) {
                Image(systemName: model.biometricAvailability.symbol).font(.system(size: 20)).accessibilityHidden(true)
                Text(model.strings(.unlockWith, model.biometricAvailability.name))
            }
        }
        .buttonStyle(.action(.filled, fills: true, height: 56))
        .disabled(model.busy)
        .accessibilityIdentifier("biometricUnlock")
    }

    private func unlock() {
        let secret = usesRecoveryKey ? recoveryKey : password
        guard !model.busy, !secret.isBlank else { return }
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
