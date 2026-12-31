import StadeUI
import SwiftUI
import WaultKit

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

struct ChoiceDialog<Value: Hashable>: View {
    @Environment(\.strings) private var strings
    @Binding var isPresented: Bool
    let title: String
    let options: [Value]
    let selected: Value
    let label: (Value) -> String
    let choose: (Value) -> Void

    var body: some View {
        AlertCard(title: title) {
            RowGroup {
                ForEach(Array(options.enumerated()), id: \.element) { index, option in
                    let isSelected = option == selected
                    RowButton(title: label(option), position: .at(index, of: options.count)) {
                        choose(option)
                        isPresented = false
                    } trailing: { if isSelected { SelectedCheck() } }
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        } actions: {
            Button(strings(.close)) { isPresented = false }.accessibilityIdentifier("dialogClose")
        }
    }
}

struct MasterPasswordDialog: View {
    @Environment(AppModel.self) private var model
    @State private var current = ""
    @State private var next = ""
    @State private var confirmation = ""
    @State private var error: TextKey?
    @State private var working = false
    @State private var resets: Bool?
    @Binding var isPresented: Bool

    private var isReset: Bool { resets ?? model.settings.needsNewMasterPassword }

    var body: some View {
        AlertCard(title: model.strings(isReset ? .resetPasswordTitle : .settingsChangeMasterPassword)) {
            VStack(alignment: .leading, spacing: 8) {
                if isReset {
                    Text(model.strings(.resetPasswordBody))
                } else {
                    field(.currentPasswordLabel, $current, "currentPassword", isInvalid: error == .wrongCurrentPassword)
                }
                field(.newPasswordLabel, $next, "nextPassword", isInvalid: error == .masterPasswordTooWeak || error == .passwordIsDuress)
                StrengthBar(password: next)
                field(.masterPasswordConfirmLabel, $confirmation, "confirmNext", isInvalid: error == .masterPasswordMismatch, submit: save)
                if let error { ErrorText(text: model.strings(error)) }
            }
            .disabled(working)
        } actions: {
            Button(model.strings(isReset ? .resetPasswordLater : .cancel)) { isPresented = false }
                .disabled(working)
                .accessibilityIdentifier("cancel")
            Button(model.strings(.save), action: save)
                .disabled(working || next.isEmpty || !isReset && current.isEmpty)
                .accessibilityIdentifier("save")
        }
        .onAppear { resets = resets ?? model.settings.needsNewMasterPassword }
    }

    private func field(
        _ title: TextKey, _ text: Binding<String>, _ identifier: String, isInvalid: Bool, submit: @escaping () -> Void = {}
    ) -> some View {
        OutlinedField(
            title: model.strings(title), text: text, identifier: identifier, kind: .secret, isInvalid: isInvalid, onSubmit: submit
        )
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
                if outcome == .changed { isPresented = false }
            }
        }
    }
}

struct DuressDialog: View {
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var confirmation = ""
    @State private var error: TextKey?
    @State private var working = false
    @Binding var isPresented: Bool

    var body: some View {
        AlertCard(title: model.strings(.settingsDuressPassword)) {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.strings(.settingsDuressPasswordBody))
                Text(model.strings(.duressPasswordWarning)).typography(.bodySmall)
                OutlinedField(
                    title: model.strings(.settingsDuressPassword), text: $password, identifier: "newDuress", kind: .secret,
                    isInvalid: error == .masterPasswordTooWeak || error == .duressIsMaster, submitLabel: .next
                )
                OutlinedField(
                    title: model.strings(.duressPasswordConfirmLabel), text: $confirmation, identifier: "confirmDuress", kind: .secret,
                    isInvalid: error == .masterPasswordMismatch, onSubmit: save
                )
                if let error { ErrorText(text: model.strings(error)) }
            }
            .disabled(working)
        } actions: {
            if model.settings.hasDuressPassword {
                Button(model.strings(.settingsRemoveDuress)) {
                    working = true
                    Task {
                        await model.removeDuressPassword()
                        isPresented = false
                    }
                }
                .buttonStyle(.action(.textDestructive))
                .disabled(working)
                .accessibilityIdentifier("removeDuress")
            }
            Button(model.strings(.cancel)) { isPresented = false }.disabled(working).accessibilityIdentifier("cancel")
            Button(model.strings(.save), action: save).disabled(working || password.isEmpty).accessibilityIdentifier("save")
        }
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
                if outcome == .changed { isPresented = false }
            }
        }
    }
}

struct BiometricDialog: View {
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var error: TextKey?
    @State private var working = false
    @Binding var isPresented: Bool

    var body: some View {
        AlertCard(title: model.biometricAvailability.name) {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.strings(.biometricNeedsPassword))
                OutlinedField(
                    title: model.strings(.masterPasswordLabel), text: $password, identifier: "biometricPassword", kind: .secret,
                    isInvalid: error != nil, onSubmit: enable
                )
                if let error { ErrorText(text: model.strings(error)) }
            }
            .disabled(working)
        } actions: {
            Button(model.strings(.cancel)) { isPresented = false }.disabled(working).accessibilityIdentifier("cancel")
            Button(model.strings(.confirm), action: enable).disabled(working || password.isBlank).accessibilityIdentifier("save")
        }
    }

    private func enable() {
        guard !working, !password.isBlank else { return }
        working = true
        error = nil
        Task {
            switch await model.enableBiometrics(password: password) {
            case .enabled: isPresented = false
            case .cancelled: break
            case .wrongPassword: error = .wrongCurrentPassword
            case .failed: error = .operationFailed
            }
            working = false
        }
    }
}
