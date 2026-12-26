import StadeUI
import SwiftUI
import WaultKit

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSceneCaptured) private var isCaptured
    @Environment(\.stadePalette) private var palette

    var body: some View {
        @Bindable var model = model
        ZStack {
            palette.background.color.ignoresSafeArea()
            stage
            if isCaptured { captureCover }
        }
        .tint(palette.primary.color)
        .font(StadeFont.body)
        .foregroundStyle(palette.onBackground.color)
        .sensoryFeedback(.success, trigger: model.copies)
        .sensoryFeedback(trigger: model.stage) { _, stage in stage == .unlocked ? .success : nil }
        .sensoryFeedback(trigger: model.unlockMessage) { _, message in message == nil ? nil : .error }
        .alert(model.strings(.operationFailed), isPresented: $model.showsFailure) {
            Button(model.strings(.close), role: .cancel) {}
        }
        .alert(model.strings(.duressRemovedTitle), isPresented: $model.showsDuressRemoval) {
            Button(model.strings(.close), role: .cancel) {}
        } message: {
            Text(model.strings(.duressRemovedBody))
        }
    }

    @ViewBuilder private var stage: some View {
        switch model.stage {
        case .loading: ProgressView().accessibilityLabel(model.strings(.loading))
        case .onboarding: OnboardingScreen()
        case .recoveryKey(let key): RecoveryKeyScreen(recoveryKey: key)
        case .locked: LockScreen()
        case .unlocked: HomeView()
        case .unreadable: problem(.vaultUnreadableTitle, .vaultUnreadableBody)
        case .unavailable: problem(.databaseSchemaFailedTitle, .databaseSchemaFailedBody)
        }
    }

    private func problem(_ title: TextKey, _ message: TextKey) -> some View {
        VStack {
            StadeEmptyState(systemImage: "exclamationmark.lock.fill", title: model.strings(title), message: model.strings(message))
            Button(model.strings(.tryAgain)) { Task { await model.open() } }
                .buttonStyle(StadeFilledButtonStyle())
                .padding(24)
        }
        .frame(maxWidth: 480)
    }

    private var captureCover: some View {
        ZStack {
            StadePrivacyCover(mark: WaultMark.shape)
            Text(model.strings(.screenCaptured)).padding(.top, 180).padding(.horizontal, 32)
        }
        .multilineTextAlignment(.center)
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView {
            VaultScreen().tabItem { Label(model.strings(.tabVault), systemImage: "lock.square.stack.fill") }
            AuthenticatorScreen().tabItem { Label(model.strings(.tabAuthenticator), systemImage: "shield.lefthalf.filled") }
            GeneratorScreen().tabItem { Label(model.strings(.tabGenerator), systemImage: "wand.and.stars") }
            HealthScreen().tabItem { Label(model.strings(.tabHealth), systemImage: "waveform.path.ecg") }
            SettingsScreen().tabItem { Label(model.strings(.tabSettings), systemImage: "gearshape.fill") }
        }
        .sheet(isPresented: $model.promptsPasswordReset) { MasterPasswordSheet() }
    }
}
