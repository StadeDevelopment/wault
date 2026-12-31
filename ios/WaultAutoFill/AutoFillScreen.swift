import StadeUI
import SwiftUI
import WaultKit

struct AutoFillScreen: View {
    let model: AutoFillModel
    let choose: (AutoFillModel.Credential) -> Void
    let cancel: () -> Void

    @Environment(\.stadePalette) private var palette
    @State private var password = ""
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            TitleRow(title: model.strings(.autofillTitle)) {
                CircleIconButton(icon: .close, label: model.strings(.cancel), identifier: "cancel", action: cancel)
            }
            Page {
                switch model.stage {
                case .opening: ProgressView().frame(maxWidth: .infinity, minHeight: 240)
                case .noVault: EmptyMessage(title: model.strings(.autofillNoVault))
                case .locked: lock
                case .unlocked: list
                }
            }
        }
        .environment(\.strings, model.strings)
        .tint(palette.primary.color)
        .typography(.bodyMedium)
        .foregroundStyle(palette.onBackground.color)
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .task {
            await model.open()
            await model.unlockWithBiometrics()
        }
    }

    @ViewBuilder private var lock: some View {
        OutlinedField(
            title: model.strings(.masterPasswordLabel), text: $password, identifier: "masterPassword", kind: .secret,
            isInvalid: model.message != nil, submitLabel: .go, onSubmit: unlock
        )
        if let message = model.message { ErrorText(text: text(for: message)).padding(.top, 8) }
        Button(model.strings(.unlock), action: unlock)
            .buttonStyle(.action(.filled, fills: true))
            .disabled(model.busy || password.isBlank)
            .padding(.top, 16)
        if model.canUseBiometrics {
            Button(model.strings(.unlockWith, model.biometricAvailability.name)) { Task { await model.unlockWithBiometrics() } }
                .buttonStyle(.action(.text, fills: true))
                .disabled(model.busy)
                .padding(.top, 8)
        }
    }

    @ViewBuilder private var list: some View {
        OutlinedField(title: model.strings(.search), text: $query, identifier: "autofillSearch", submitLabel: .search)
        let matches = query.isBlank ? model.matches : []
        let known = Set(matches.map(\.id))
        let others = ItemSearch.filter(model.logins, query: query).filter { !known.contains($0.id) }
        if let service = model.services.first, !matches.isEmpty {
            SectionLabel(model.strings(.autofillMatches, LoginMatcher.displayName(service)))
            rows(matches)
        }
        if !others.isEmpty {
            SectionLabel(model.strings(.autofillOthers))
            rows(others)
        }
        if matches.isEmpty, others.isEmpty {
            EmptyMessage(title: model.strings(model.logins.isEmpty ? .autofillEmpty : .noResults), message: query)
        }
    }

    private func rows(_ items: [VaultItem]) -> some View {
        RowGroup {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                RowButton(title: item.displayTitle, subtitle: item.subtitle, icon: item.type.icon, position: .at(index, of: items.count)) {
                    if let credential = model.credential(for: item) { choose(credential) }
                }
            }
        }
    }

    private func unlock() {
        guard !model.busy, !password.isBlank else { return }
        let secret = password
        password = ""
        Task { await model.unlock(secret) }
    }

    private func text(for message: AutoFillModel.Message) -> String {
        switch message {
        case .wrongPassword(let remaining): model.strings(.wrongPasswordRemaining, remaining)
        case .lockedOut(let until):
            model.strings(.retryIn, model.strings.remaining(max(1, Int(until.timeIntervalSinceNow.rounded(.up)))))
        case .failed: model.strings(.operationFailed)
        }
    }
}
