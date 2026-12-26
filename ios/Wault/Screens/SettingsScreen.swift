import StadeSecurity
import StadeUI
import SwiftUI
import WaultKit

struct SettingsScreen: View {
    private enum Dialog: String, Identifiable {
        case changePassword
        case biometrics
        case duress
        case importing
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @State private var dialog: Dialog?
    @State private var confirmsWipe = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Screen {
                StadeSectionLabel(model.strings(.settingsSecurity))
                choice(.settingsAutoLock, "timer", .top, selection: Binding {
                    model.settings.autoLockSeconds
                } set: { seconds in
                    Task { await model.perform { try await $0.setAutoLockSeconds(seconds) } }
                }, VaultSession.autoLockOptions, label: autoLockLabel)
                biometricRow
                ToggleRow(
                    title: model.strings(.settingsClipboardClear), systemImage: "doc.on.clipboard",
                    isOn: Binding { model.settings.clearsClipboard } set: { enabled in
                        Task { await model.perform { try await $0.setClearsClipboard(enabled) } }
                    },
                    position: .middle
                )
                RowButton(
                    title: model.strings(.settingsChangeMasterPassword), subtitle: model.strings(.settingsChangeMasterPasswordBody),
                    systemImage: "key.fill", position: .middle, identifier: "changePassword"
                ) { dialog = .changePassword } trailing: { Chevron() }
                RowButton(
                    title: model.strings(.settingsDuressPassword),
                    subtitle: model.strings(model.settings.hasDuressPassword ? .settingsDuressPasswordSet : .settingsDuressPasswordNone),
                    systemImage: "flame.fill", position: .bottom, identifier: "duressPassword"
                ) { dialog = .duress } trailing: { Chevron() }
                Text(model.strings(.settingsAutoLockHint)).font(StadeFont.bodySmall).foregroundStyle(.secondary).padding(12)

                StadeSectionLabel(model.strings(.devicesTitle))
                NavigationLink { DevicesScreen() } label: {
                    let paired = model.devices.count { !$0.revoked }
                    StadeRow(
                        title: model.strings(.devicesTitle),
                        subtitle: paired == 0 ? model.strings(.settingsDevicesNone) : model.strings.plural(.settingsDevicesCount, paired),
                        systemImage: "ipad.and.iphone"
                    ) { Chevron() }
                }
                .buttonStyle(StadePressStyle())
                .accessibilityIdentifier("devices")

                StadeSectionLabel(model.strings(.settingsData))
                RowButton(
                    title: model.strings(.importTitle), subtitle: model.strings(.importBody),
                    systemImage: "square.and.arrow.down", identifier: "importPasswords"
                ) { dialog = .importing } trailing: { Chevron() }

                StadeSectionLabel(model.strings(.settingsAppearance))
                choice(.settingsTheme, "circle.lefthalf.filled", .top, selection: $model.theme, AppTheme.allCases) {
                    switch $0 {
                    case .system: model.strings(.themeSystem)
                    case .light: model.strings(.themeLight)
                    case .dark: model.strings(.themeDark)
                    }
                }
                choice(.settingsLanguage, "globe", .bottom, selection: $model.language, StadeLanguage.allCases) { $0.displayName }

                StadeSectionLabel(model.strings(.settingsAbout))
                StadeRow(
                    title: model.strings(.aboutPrivacy), subtitle: model.strings(.aboutPrivacyBody),
                    systemImage: "hand.raised.fill", position: .top
                )
                StadeRow(
                    title: model.strings(.aboutNoServers), subtitle: model.strings(.aboutNoServersBody),
                    systemImage: "iphone", position: .middle
                )
                NavigationLink { LicensesScreen() } label: {
                    StadeRow(title: model.strings(.openSourceLicenses), systemImage: "doc.text.fill", position: .middle) { Chevron() }
                }
                .buttonStyle(StadePressStyle())
                .accessibilityIdentifier("licenses")
                RowButton(
                    title: model.strings(.settingsWipeVault), subtitle: model.strings(.settingsWipeVaultBody),
                    systemImage: "trash.fill", position: .bottom, destructive: true, identifier: "wipe"
                ) { confirmsWipe = true } trailing: { EmptyView() }

                VStack(spacing: 6) {
                    VectorMark.stade.fill(.secondary).frame(width: 24, height: 24).accessibilityHidden(true)
                    Text("Wault \(version)")
                    Text(model.strings(.byStade))
                }
                .font(StadeFont.bodySmall)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 28)
            }
            .navigationTitle(model.strings(.tabSettings))
            .alert(model.strings(.settingsWipeVault), isPresented: $confirmsWipe) {
                Button(model.strings(.wipeConfirm), role: .destructive) { Task { _ = await model.wipe() } }
                Button(model.strings(.cancel), role: .cancel) {}
            } message: {
                Text(model.strings(.settingsWipeVaultBody))
            }
        }
        .sheet(item: $dialog) { dialog in
            switch dialog {
            case .changePassword: MasterPasswordSheet()
            case .biometrics: BiometricSheet()
            case .duress: DuressSheet()
            case .importing: PasswordImportSheet()
            }
        }
    }

    @ViewBuilder private var biometricRow: some View {
        let availability = model.biometricAvailability
        switch availability {
        case .unavailable: EmptyView()
        case .notEnrolled:
            StadeRow(
                title: availability.name, subtitle: model.strings(.biometricNotEnrolled, availability.name),
                systemImage: availability.symbol, position: .middle
            )
        case .ready:
            ToggleRow(
                title: availability.name, subtitle: model.strings(.biometricBody, availability.name),
                systemImage: availability.symbol,
                isOn: Binding { model.settings.biometricUnlock } set: { enabled in
                    if enabled { dialog = .biometrics } else { Task { await model.disableBiometrics() } }
                },
                position: .middle, identifier: "biometrics"
            )
        }
    }

    private func choice<Value: Hashable>(
        _ title: TextKey, _ symbol: String, _ position: GroupPosition, selection: Binding<Value>,
        _ values: [Value], label: @escaping (Value) -> String
    ) -> some View {
        Menu {
            Picker(model.strings(title), selection: selection) {
                ForEach(values, id: \.self) { Text(label($0)).tag($0) }
            }
        } label: {
            StadeRow(title: model.strings(title), subtitle: label(selection.wrappedValue), systemImage: symbol, position: position) {
                Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier(title.rawValue)
    }

    private func autoLockLabel(_ seconds: Int) -> String {
        switch seconds {
        case ..<0: model.strings(.autoLockNever)
        case 0: model.strings(.autoLockImmediate)
        case ..<60: model.strings(.autoLockSeconds, seconds)
        case ..<3600: model.strings.plural(.autoLockMinutes, seconds / 60)
        default: model.strings.plural(.autoLockHours, seconds / 3600)
        }
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

extension AppModel.PasswordChange {
    var message: TextKey? {
        switch self {
        case .changed: nil
        case .wrongCurrent: .wrongCurrentPassword
        case .matchesDuress: .passwordIsDuress
        case .matchesMaster: .duressIsMaster
        case .failed: .operationFailed
        }
    }
}

struct MasterPasswordSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var next = ""
    @State private var confirmation = ""
    @State private var error: TextKey?
    @State private var working = false
    @State private var resets: Bool?

    private var isReset: Bool { resets ?? model.settings.needsNewMasterPassword }

    var body: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: 12) {
                    if isReset {
                        Text(model.strings(.resetPasswordBody)).foregroundStyle(.secondary)
                    } else {
                        StadeSecretField(text: $current, labels: model.secretLabels(.currentPasswordLabel), identifier: "currentPassword",
                                         isInvalid: error == .wrongCurrentPassword)
                    }
                    StadeSecretField(text: $next, labels: model.secretLabels(.newPasswordLabel), identifier: "nextPassword",
                                     isInvalid: error == .masterPasswordTooWeak || error == .passwordIsDuress)
                    if !next.isEmpty { StrengthView(entropyBits: StrengthMeter.evaluate(next).entropyBits) }
                    StadeSecretField(text: $confirmation, labels: model.secretLabels(.masterPasswordConfirmLabel), identifier: "confirmNext",
                                     isInvalid: error == .masterPasswordMismatch, onSubmit: save)
                    if let error { ErrorText(text: model.strings(error)) }
                }
                .padding(.top, 12)
            }
            .navigationTitle(model.strings(isReset ? .resetPasswordTitle : .settingsChangeMasterPassword))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.strings(isReset ? .resetPasswordLater : .cancel)) { dismiss() }
                        .disabled(working)
                        .accessibilityIdentifier("cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.strings(.save), action: save)
                        .disabled(working || next.isEmpty || !isReset && current.isEmpty)
                        .accessibilityIdentifier("save")
                }
            }
        }
        .interactiveDismissDisabled(working)
        .onAppear { resets = resets ?? model.settings.needsNewMasterPassword }
    }

    private func save() {
        guard !working else { return }
        if !StrengthMeter.isAcceptableMasterPassword(next) {
            error = .masterPasswordTooWeak
        } else if next != confirmation {
            error = .masterPasswordMismatch
        } else {
            working = true
            error = nil
            Task {
                let outcome = isReset
                    ? await model.resetMasterPassword(next)
                    : await model.changeMasterPassword(current: current, new: next)
                working = false
                error = outcome.message
                if outcome == .changed { dismiss() }
            }
        }
    }
}

private struct DuressSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""
    @State private var error: TextKey?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.strings(.settingsDuressPasswordBody))
                    StadeSecretField(text: $password, labels: model.secretLabels(.settingsDuressPassword), identifier: "newDuress",
                                     submitLabel: .next, isInvalid: error == .masterPasswordTooWeak || error == .duressIsMaster)
                    StadeSecretField(text: $confirmation, labels: model.secretLabels(.duressPasswordConfirmLabel), identifier: "confirmDuress",
                                     isInvalid: error == .masterPasswordMismatch, onSubmit: save)
                    if let error { ErrorText(text: model.strings(error)) }
                    Text(model.strings(.duressPasswordWarning)).font(StadeFont.bodySmall).foregroundStyle(.secondary)
                    if model.settings.hasDuressPassword {
                        Button(model.strings(.settingsRemoveDuress)) {
                            Task {
                                await model.removeDuressPassword()
                                dismiss()
                            }
                        }
                        .buttonStyle(StadeFilledButtonStyle(.destructive))
                        .disabled(working)
                        .accessibilityIdentifier("removeDuress")
                    }
                }
                .padding(.top, 12)
            }
            .navigationTitle(model.strings(.settingsDuressPassword))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.strings(.cancel)) { dismiss() }.disabled(working).accessibilityIdentifier("cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.strings(.save), action: save).disabled(working || password.isEmpty).accessibilityIdentifier("save")
                }
            }
        }
        .interactiveDismissDisabled(working)
        .onChange(of: password) { error = nil }
        .onChange(of: confirmation) { error = nil }
    }

    private func save() {
        guard !working else { return }
        if !StrengthMeter.isAcceptableMasterPassword(password) {
            error = .masterPasswordTooWeak
        } else if password != confirmation {
            error = .masterPasswordMismatch
        } else {
            working = true
            Task {
                let outcome = await model.setDuressPassword(password)
                working = false
                error = outcome.message
                if outcome == .changed { dismiss() }
            }
        }
    }
}

private struct BiometricSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var error: TextKey?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.strings(.biometricNeedsPassword)).foregroundStyle(.secondary)
                    StadeSecretField(text: $password, labels: model.secretLabels(.masterPasswordLabel), identifier: "biometricPassword",
                                     isInvalid: error != nil, onSubmit: enable)
                    if let error { ErrorText(text: model.strings(error)) }
                }
                .padding(.top, 12)
            }
            .navigationTitle(model.biometricAvailability.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(model.strings(.cancel)) { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.strings(.confirm), action: enable).disabled(working || password.isBlank).accessibilityIdentifier("save")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func enable() {
        guard !working else { return }
        working = true
        error = nil
        Task {
            switch await model.enableBiometrics(password: password) {
            case .enabled: dismiss()
            case .cancelled: break
            case .wrongPassword: error = .wrongCurrentPassword
            case .failed: error = .operationFailed
            }
            working = false
        }
    }
}

struct LicensesScreen: View {
    @Environment(AppModel.self) private var model
    @State private var catalog = try? WaultResources.licenses()

    var body: some View {
        Screen {
            if let catalog {
                Text(model.strings(.openSourceLicensesIntro)).foregroundStyle(.secondary).padding(12)
                ForEach(Array(catalog.components.enumerated()), id: \.element.id) { index, component in
                    NavigationLink { LicenseScreen(catalog: catalog, component: component) } label: {
                        StadeRow(
                            title: component.name, subtitle: "\(component.coordinate) • \(component.license)",
                            position: .at(index, of: catalog.components.count)
                        ) { Chevron() }
                    }
                    .buttonStyle(StadePressStyle())
                }
            } else {
                ErrorText(text: model.strings(.openSourceLicensesUnavailable))
            }
        }
        .navigationTitle(model.strings(.openSourceLicenses))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseScreen: View {
    @Environment(AppModel.self) private var model
    let catalog: LicenseCatalog
    let component: LicensedComponent

    var body: some View {
        Screen {
            StadeRow(title: component.license, subtitle: component.coordinate, position: .single)
            if let attribution = component.attribution { Text(attribution).padding(12) }
            if let source = component.source, let url = URL(string: source) {
                Link(destination: url) { Label(model.strings(.openSourceLicensesSource), systemImage: "arrow.up.forward.square") }
                    .frame(minHeight: 44)
                    .padding(.horizontal, 12)
            }
            ForEach(component.texts, id: \.self) { digest in
                StadeSectionLabel(model.strings(.openSourceLicensesText))
                Text((try? catalog.text(digest)) ?? model.strings(.openSourceLicensesUnavailable))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
            }
        }
        .navigationTitle(component.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
