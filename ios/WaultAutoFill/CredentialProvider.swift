import AuthenticationServices
import StadeSecurity
import SwiftUI
import WaultKit

final class CredentialProvider: ASCredentialProviderViewController {
    private var model: AutoFillModel?

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        let model = AutoFillModel(
            services: serviceIdentifiers.map(\.identifier),
            directory: VaultLocation.shared(),
            biometrics: KeychainBiometricVault(namespace: AppIdentity.keychain, account: AppIdentity.biometricAccount)
        )
        self.model = model
        show(AutoFillScreen(model: model) { [weak self] credential in
            self?.finish {
                $0.completeRequest(
                    withSelectedCredential: ASPasswordCredential(user: credential.user, password: credential.password)
                )
            }
        } cancel: { [weak self] in
            self?.finish { $0.cancelRequest(withError: ASExtensionError(.userCanceled)) }
        })
    }

    override func provideCredentialWithoutUserInteraction(for credentialIdentity: ASPasswordCredentialIdentity) {
        extensionContext.cancelRequest(withError: ASExtensionError(.userInteractionRequired))
    }

    override func prepareInterfaceToProvideCredential(for credentialIdentity: ASPasswordCredentialIdentity) {
        prepareCredentialList(for: [credentialIdentity.serviceIdentifier])
    }

    private func finish(_ action: @escaping (ASCredentialProviderExtensionContext) -> Void) {
        let model = model
        self.model = nil
        Task {
            await model?.close()
            action(extensionContext)
        }
    }

    private func show(_ screen: some View) {
        children.forEach { child in
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        let host = UIHostingController(rootView: screen)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}
