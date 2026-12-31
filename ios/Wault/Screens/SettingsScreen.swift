import StadeUI
import SwiftUI
import WaultKit

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette

    var body: some View {
        Page {
            ScreenHeader(title: model.strings(.settingsTitle))
            identity.padding(.bottom, 24)
            RowGroup {
                row(.settingsAppearance, .settingsAppearanceBody, .palette, .appearance, .top)
                row(.settingsSecurity, .settingsSecurityBody, .security, .security, .middle)
                row(.settingsAutofillSection, .settingsAutofillSectionBody, .keyboard, .autofill, .bottom)
            }
            .padding(.bottom, 20)
            RowGroup {
                row(.settingsSyncSection, .settingsSyncSectionBody, .devices, .sync, .top)
                row(.settingsDataSection, .settingsDataSectionBody, .storage, .data, .middle)
                row(.settingsLanguage, .settingsLanguageSectionBody, .language, .language, .bottom)
            }
            .padding(.bottom, 20)
            row(.settingsAbout, .settingsAboutSectionBody, .info, .about, .single).padding(.bottom, 20)
            RowButton(title: model.strings(.lockNow), icon: .lock, identifier: "settingsLockNow") { model.lockNow() }
        }
    }

    private var identity: some View {
        HStack(spacing: 16) {
            WaultMark.shape
                .fill(palette.surface.color)
                .frame(width: 34, height: 34)
                .frame(width: 56, height: 56)
                .background(palette.onBackground.color, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    Text(verbatim: "Wault").typography(.headlineSmall)
                    Text(verbatim: "v\(AppIdentity.version)").typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color)
                }
                HStack(spacing: 6) {
                    VectorMark.stade.fill(palette.onSurfaceVariant.color).frame(width: 14, height: 14).accessibilityHidden(true)
                    Text(model.strings(.byStade)).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 28))
        .accessibilityElement(children: .combine)
    }

    private func row(
        _ title: TextKey, _ subtitle: TextKey, _ icon: WaultIcon, _ section: SettingsSection, _ position: GroupPosition
    ) -> some View {
        RowButton(
            title: model.strings(title), subtitle: model.strings(subtitle), icon: icon, position: position,
            identifier: "settings.\(section)"
        ) { model.open(.settings(section)) } trailing: { Chevron() }
    }
}

struct SettingsDetailScreen: View {
    @Environment(AppModel.self) private var model
    let section: SettingsSection

    var body: some View {
        Page {
            ScreenHeader(title: model.strings(section.title), onBack: model.back)
            switch section {
            case .appearance: AppearanceSection()
            case .security: SecuritySection()
            case .autofill: AutofillSection()
            case .sync: SyncSection()
            case .data: DataSection()
            case .language: LanguageSection()
            case .about: AboutSection()
            case .licenses: LicensesSection()
            }
        }
    }
}

private extension SettingsSection {
    var title: TextKey {
        switch self {
        case .appearance: .settingsAppearance
        case .security: .settingsSecurity
        case .autofill: .settingsAutofillSection
        case .sync: .settingsSyncSection
        case .data: .settingsDataSection
        case .language: .settingsLanguage
        case .about: .settingsAbout
        case .licenses: .openSourceLicenses
        }
    }
}

private struct AppearanceSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SectionLabel(model.strings(.settingsTheme), top: 0)
        RowGroup {
            ForEach(Array(AppTheme.allCases.enumerated()), id: \.element) { index, theme in
                let isSelected = model.theme == theme
                RowButton(
                    title: model.strings(theme.label), icon: theme.icon, position: .at(index, of: AppTheme.allCases.count),
                    identifier: "theme.\(theme.rawValue)"
                ) { model.theme = theme } trailing: { if isSelected { SelectedCheck() } }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

private extension AppTheme {
    var label: TextKey {
        switch self {
        case .system: .themeSystem
        case .light: .themeLight
        case .dark: .themeDark
        }
    }

    var icon: WaultIcon {
        switch self {
        case .system: .layers
        case .light: .palette
        case .dark: .darkMode
        }
    }
}

private struct SecuritySection: View {
    @Environment(AppModel.self) private var model
    @State private var choosesTimeout = false
    @State private var enrolsBiometrics = false
    @State private var changesPassword = false
    @State private var editsDuress = false

    var body: some View {
        RowGroup {
            RowButton(
                title: model.strings(.settingsAutoLock), subtitle: label(model.settings.autoLockSeconds), icon: .schedule, position: .top,
                identifier: "settingsAutoLock"
            ) { choosesTimeout = true } trailing: { Chevron() }
            biometrics
            SwitchRow(
                title: model.strings(.settingsClipboardClear), icon: .contentPaste,
                isOn: Binding { model.settings.clearsClipboard } set: { enabled in
                    Task { await model.perform { try await $0.setClearsClipboard(enabled) } }
                },
                position: .bottom, identifier: "clipboardClear"
            )
        }
        .padding(.bottom, 20)
        RowGroup {
            RowButton(
                title: model.strings(.settingsChangeMasterPassword), subtitle: model.strings(.settingsChangeMasterPasswordBody),
                icon: .key, position: .top, identifier: "changePassword"
            ) { changesPassword = true } trailing: { Chevron() }
            RowButton(
                title: model.strings(.settingsDuressPassword),
                subtitle: model.strings(model.settings.hasDuressPassword ? .settingsDuressPasswordSet : .settingsDuressPasswordNone),
                icon: .shield, position: .bottom, identifier: "duressPassword"
            ) { editsDuress = true } trailing: { Chevron() }
        }
        FootNote(model.strings(.settingsAutoLockHint))
            .dialog(isPresented: $choosesTimeout) {
                ChoiceDialog(
                    isPresented: $choosesTimeout, title: model.strings(.settingsAutoLock), options: VaultSession.autoLockOptions,
                    selected: model.settings.autoLockSeconds, label: label
                ) { seconds in Task { await model.perform { try await $0.setAutoLockSeconds(seconds) } } }
            }
            .dialog(isPresented: $enrolsBiometrics, dismissable: false) { BiometricDialog(isPresented: $enrolsBiometrics) }
            .dialog(isPresented: $changesPassword, dismissable: false) { MasterPasswordDialog(isPresented: $changesPassword) }
            .dialog(isPresented: $editsDuress, dismissable: false) { DuressDialog(isPresented: $editsDuress) }
    }

    @ViewBuilder private var biometrics: some View {
        let availability = model.biometricAvailability
        switch availability {
        case .unavailable: EmptyView()
        case .notEnrolled:
            Row(
                title: availability.name, subtitle: model.strings(.biometricNotEnrolled, availability.name),
                symbol: availability.symbol, position: .middle
            )
            .disabled(true)
        case .ready:
            SwitchRow(
                title: availability.name, subtitle: model.strings(.biometricBody, availability.name), symbol: availability.symbol,
                isOn: Binding { model.settings.biometricUnlock } set: { enabled in
                    if enabled { enrolsBiometrics = true } else { Task { await model.disableBiometrics() } }
                },
                position: .middle, identifier: "biometrics"
            )
        }
    }

    private func label(_ seconds: Int) -> String {
        switch seconds {
        case ..<0: model.strings(.autoLockNever)
        case 0: model.strings(.autoLockImmediate)
        case ..<60: model.strings(.autoLockSeconds, seconds)
        case ..<3600: model.strings.plural(.autoLockMinutes, seconds / 60)
        default: model.strings.plural(.autoLockHours, seconds / 3600)
        }
    }
}

private struct SyncSection: View {
    @Environment(AppModel.self) private var model
    @State private var working = false

    var body: some View {
        let paired = model.devices.count { !$0.revoked }
        RowGroup {
            SwitchRow(
                title: model.strings(.settingsSyncEnabled), subtitle: model.strings(.settingsSyncEnabledBody), icon: .sync,
                isOn: change({ model.settings.syncsDevices }, model.setSyncsDevices), position: .top, identifier: "syncEnabled"
            )
            SwitchRow(
                title: model.strings(.settingsLocalNetwork), subtitle: model.strings(.settingsLocalNetworkBody), icon: .wifi,
                isOn: change({ model.settings.usesLocalNetwork }, model.setUsesLocalNetwork), position: .middle, identifier: "localNetwork"
            )
            RowButton(
                title: model.strings(.devicesTitle),
                subtitle: paired == 0 ? model.strings(.settingsDevicesNone) : model.strings.plural(.settingsDevicesCount, paired),
                icon: .devices, position: .bottom, identifier: "devices"
            ) { model.push(.devices) } trailing: { Chevron() }
        }
        .disabled(working)
        FootNote(model.strings(.syncScopeBody))
    }

    private func change(_ value: @escaping () -> Bool, _ apply: @escaping (Bool) async -> Void) -> Binding<Bool> {
        Binding { value() } set: { enabled in
            guard !working else { return }
            working = true
            Task {
                await apply(enabled)
                working = false
            }
        }
    }
}

private struct DataSection: View {
    @Environment(AppModel.self) private var model
    @State private var choosesFile = false
    @State private var preview: VaultImportPreview?
    @State private var message: String?
    @State private var confirmsWipe = false

    var body: some View {
        RowButton(
            title: model.strings(.importTitle), subtitle: message ?? model.strings(.importBody), icon: .upload,
            identifier: "importPasswords"
        ) {
            message = nil
            choosesFile = true
        } trailing: { Chevron() }
            .padding(.bottom, 20)
            .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
                guard case .success(let url) = result else { return }
                preview = ImportFile.text(at: url).flatMap(VaultImport.preview)
                if preview == nil { message = model.strings(.importUnrecognised) }
            }
            .dialog(isPresented: Binding { preview != nil } set: { if !$0 { preview = nil } }) {
                if let preview {
                    PasswordImportDialog(preview: preview) { count in
                        message = count.map { model.strings.plural(.importDone, $0) }
                        self.preview = nil
                    }
                }
            }
        RowButton(
            title: model.strings(.settingsWipeVault), subtitle: model.strings(.settingsWipeVaultBody), icon: .deleteForever,
            destructive: true, identifier: "wipe"
        ) { confirmsWipe = true }
            .confirmation(
                model.strings(.settingsWipeVault), message: model.strings(.settingsWipeVaultBody), icon: .warning,
                isPresented: $confirmsWipe, confirm: model.strings(.delete)
            ) { Task { _ = await model.wipe() } }
    }
}

private struct LanguageSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        RowGroup {
            ForEach(Array(StadeLanguage.allCases.enumerated()), id: \.element) { index, language in
                let isSelected = model.language == language
                RowButton(
                    title: language.displayName, icon: .language, position: .at(index, of: StadeLanguage.allCases.count),
                    identifier: "language.\(language.rawValue)"
                ) { model.language = language } trailing: { if isSelected { SelectedCheck() } }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        FootNote(model.strings(.settingsLanguageBody))
    }
}

private struct AboutSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        RowGroup {
            Row(title: "Wault \(AppIdentity.version)", subtitle: model.strings(.byStade), position: .top)
            Row(title: model.strings(.aboutNoServers), subtitle: model.strings(.aboutNoServersBody), position: .middle)
            Row(title: model.strings(.aboutPrivacy), subtitle: model.strings(.aboutPrivacyBody), position: .middle)
            RowButton(
                title: model.strings(.openSourceLicenses), subtitle: model.strings(.openSourceLicensesSubtitle), position: .bottom,
                identifier: "licenses"
            ) { model.push(.settings(.licenses)) }
        }
        FootNote(model.strings(.settingsAboutBody))
    }
}

private struct LicensesSection: View {
    @Environment(AppModel.self) private var model
    @State private var catalog = try? WaultResources.licenses()
    @State private var expanded: Set<String> = []

    var body: some View {
        if let catalog {
            FootNote(model.strings(.openSourceLicensesIntro)).padding(.bottom, 16)
            LazyVStack(spacing: 2) {
                ForEach(Array(catalog.components.enumerated()), id: \.element.id) { index, component in
                    let isExpanded = expanded.contains(component.id)
                    let isLast = index == catalog.components.count - 1
                    RowButton(
                        title: component.name, subtitle: component.license,
                        position: isLast && isExpanded ? (index == 0 ? .top : .middle) : .at(index, of: catalog.components.count)
                    ) { expanded.formSymmetricDifference([component.id]) }
                        .accessibilityValue(model.strings(isExpanded ? .openSourceLicensesExpanded : .openSourceLicensesCollapsed))
                    if isExpanded { LicenseDetails(catalog: catalog, component: component, position: isLast ? .bottom : .middle) }
                }
            }
        } else {
            FootNote(model.strings(.openSourceLicensesUnavailable))
        }
    }
}

private struct LicenseDetails: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let catalog: LicenseCatalog
    let component: LicensedComponent
    let position: GroupPosition

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(component.coordinate).typography(.labelMedium)
            if let attribution = component.attribution { Text(attribution).typography(.bodySmall) }
            if let source = component.source {
                Text(verbatim: "\(model.strings(.openSourceLicensesSource)): \(source)").typography(.bodySmall)
            }
            ForEach(component.texts, id: \.self) { digest in
                Text(model.strings(.openSourceLicensesText))
                    .typography(.titleSmall)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 12)
                Text((try? catalog.text(digest)) ?? model.strings(.openSourceLicensesUnavailable))
                    .typography(.bodySmall, design: .monospaced)
                    .foregroundStyle(palette.onSurfaceVariant.color)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(palette.surfaceContainer.color, in: position.outline(pressed: false))
    }
}
