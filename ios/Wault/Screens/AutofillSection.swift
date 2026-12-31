import AuthenticationServices
import StadeUI
import SwiftUI
import WaultKit

struct AutofillSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @State private var isEnabled = false

    private static let isBundled: Bool = {
        guard let folder = Bundle.main.builtInPlugInsURL,
              let contents = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return false }
        return contents.contains { $0.pathExtension == "appex" }
    }()

    var body: some View {
        if Self.isBundled {
            RowButton(
                title: model.strings(.autofillServiceTitle), subtitle: model.strings(.autofillServiceBody), icon: .keyboard,
                identifier: "autofillService"
            ) {
                Task { try? await ASSettingsHelper.openCredentialProviderAppSettings() }
            } trailing: { pill }
                .task(id: scenePhase) { isEnabled = await ASCredentialIdentityStore.shared.state().isEnabled }
        } else {
            Row(title: model.strings(.settingsAutofillSection), subtitle: model.strings(.autofillUnavailable), icon: .keyboard)
                .disabled(true)
                .accessibilityIdentifier("autofillUnavailable")
        }
    }

    private var pill: some View {
        Text(model.strings(isEnabled ? .autofillEnabled : .autofillDisabled))
            .typography(.labelMedium)
            .foregroundStyle(isEnabled ? palette.primary.color : palette.onSurfaceVariant.color)
    }
}
