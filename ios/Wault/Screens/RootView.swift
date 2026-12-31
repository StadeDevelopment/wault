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
            stage.accessibilityHidden(!model.finishedSplash)
            if !model.finishedSplash { SplashScreen { model.finishedSplash = true } }
            if isCaptured { captureCover }
        }
        .environment(\.strings, model.strings)
        .tint(palette.primary.color)
        .typography(.bodyMedium)
        .foregroundStyle(palette.onBackground.color)
        .sensoryFeedback(.success, trigger: model.copies)
        .sensoryFeedback(trigger: model.stage) { _, stage in stage == .unlocked ? .success : nil }
        .sensoryFeedback(trigger: model.unlockMessage) { _, message in message == nil ? nil : .error }
        .notice(model.strings(.operationFailed), isPresented: $model.showsFailure)
        .notice(model.strings(.duressRemovedTitle), message: model.strings(.duressRemovedBody), isPresented: $model.showsDuressRemoval)
        .notice(
            model.strings(.settingsWipeVault), message: model.wipeFailure.map { model.strings($0) }, icon: .warning,
            isPresented: Binding { model.wipeFailure != nil } set: { if !$0 { model.wipeFailure = nil } }
        )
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
        VStack(spacing: 0) {
            EmptyMessage(title: model.strings(title), message: model.strings(message))
            Button(model.strings(.tryAgain)) { Task { await model.open() } }.buttonStyle(.action())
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
    private static let twoPanelWidth: CGFloat = 700

    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        GeometryReader { proxy in
            if proxy.size.width >= Self.twoPanelWidth { TwoPanelLayout() } else { PhoneLayout() }
        }
        .dialog(isPresented: $model.promptsPasswordReset, dismissable: false) {
            MasterPasswordDialog(isPresented: $model.promptsPasswordReset)
        }
    }
}

private struct PhoneLayout: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        BarredHome(isBarShown: model.path.isEmpty) {
            NavigationStack(path: $model.path) {
                TabContent()
                    .toolbar(.hidden, for: .navigationBar)
                    .background { SwipeBack { !model.holdsEdits } }
                    .navigationDestination(for: Route.self) { route in
                        RouteScreen(route: route).toolbar(.hidden, for: .navigationBar)
                    }
            }
        }
    }
}

private struct TwoPanelLayout: View {
    private static let listWidth: CGFloat = 380

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            BarredHome(isBarShown: true) { TabContent() }.frame(width: Self.listWidth)
            Rectangle().fill(palette.outlineVariant.color).frame(width: 1).ignoresSafeArea()
            Group {
                if let route = model.path.last { RouteScreen(route: route) } else { empty }
            }
            .id(model.path.last)
            .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .mask { Rectangle().ignoresSafeArea() }
        }
        .animation(.easeInOut(duration: reduceMotion ? 0.2 : 0.3), value: model.path.last)
    }

    private var empty: some View {
        VStack(spacing: 16) {
            WaultMark.shape.fill(palette.onSurfaceVariant.color).frame(width: 104, height: 104)
            Text(model.strings(.selectItem)).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color)
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct BarredHome<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var height: CGFloat = 96
    let isBarShown: Bool
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .bottom) {
            content.environment(\.homeBarClearance, height)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HomeActionBar()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    .offset(y: isBarShown ? 0 : height + 60)
                    .opacity(isBarShown || !reduceMotion ? 1 : 0)
                    .animation(.timingCurve(0.05, 0.7, 0.1, 1, duration: 0.3), value: isBarShown)
                    .accessibilityHidden(!isBarShown)
                    .allowsHitTesting(isBarShown)
            }
            .ignoresSafeArea(.keyboard)
        }
    }
}

private struct TabContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Group {
                switch model.tab {
                case .vault: VaultScreen()
                case .authenticator: AuthenticatorScreen()
                case .generator: GeneratorScreen()
                case .health: HealthScreen()
                case .settings: SettingsScreen()
                }
            }
            .id(model.tab)
            .background(palette.background.color, ignoresSafeAreaEdges: .all)
            .transition(reduceMotion ? .opacity : slide)
        }
    }

    private var slide: AnyTransition {
        model.movesForward
            ? .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading).combined(with: .opacity))
            : .asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .trailing).combined(with: .opacity))
    }
}

struct RouteScreen: View {
    let route: Route

    var body: some View { screen.environment(\.homeBarClearance, 0) }

    @ViewBuilder private var screen: some View {
        switch route {
        case .item(let id): ItemDetailScreen(id: id)
        case .edit(let request): ItemEditScreen(request: request)
        case .settings(let section): SettingsDetailScreen(section: section)
        case .devices: DevicesScreen()
        case .pair(let joining): PairDeviceScreen(joinsNewVault: joining)
        }
    }
}

private struct SwipeBack: UIViewControllerRepresentable {
    let isAllowed: @MainActor () -> Bool

    func makeUIViewController(context: Context) -> Controller { Controller(isAllowed) }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private let isAllowed: @MainActor () -> Bool

        init(_ isAllowed: @escaping @MainActor () -> Bool) {
            self.isAllowed = isAllowed
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            navigationController?.interactivePopGestureRecognizer?.delegate = self
            navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1 && isAllowed()
        }
    }
}
