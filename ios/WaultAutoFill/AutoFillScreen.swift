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
        NavigationStack {
            Screen {
                switch model.stage {
                case .opening: ProgressView().frame(maxWidth: .infinity, minHeight: 240)
                case .noVault:
                    StadeEmptyState(systemImage: "lock.slash", title: model.strings(.autofillNoVault), message: "")
                case .locked: lock
                case .unlocked: list
                }
            }
            .navigationTitle(model.strings(.autofillTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(model.strings(.cancel), action: cancel) }
            }
        }
        .tint(palette.primary.color)
        .font(StadeFont.body)
        .foregroundStyle(palette.onBackground.color)
        .task {
            await model.open()
            await model.unlockWithBiometrics()
        }
    }

    @ViewBuilder private var lock: some View {
        VStack(alignment: .leading, spacing: 12) {
            StadeSecretField(
                text: $password,
                labels: .init(
                    title: model.strings(.masterPasswordLabel), reveal: model.strings(.revealPassword), hide: model.strings(.hidePassword)
                ),
                identifier: "masterPassword", submitLabel: .go, isInvalid: model.message != nil, onSubmit: unlock
            )
            if let message = model.message { ErrorText(text: text(for: message)) }
            Button(action: unlock) {
                if model.busy { ProgressView().tint(.gray) } else { Text(model.strings(.unlock)) }
            }
            .buttonStyle(StadeFilledButtonStyle())
            .disabled(model.busy || password.isBlank)
            if model.canUseBiometrics {
                Button { Task { await model.unlockWithBiometrics() } } label: {
                    Label(
                        model.strings(.unlockWith, model.biometricAvailability.name),
                        systemImage: model.biometricAvailability.symbol
                    )
                }
                .buttonStyle(StadeFilledButtonStyle(.tonal))
                .disabled(model.busy)
            }
        }
        .padding(.top, 12)
    }

    @ViewBuilder private var list: some View {
        FieldText(title: model.strings(.search), text: $query, identifier: "autofillSearch").padding(.top, 12)
        let matches = query.isBlank ? model.matches : []
        let known = Set(matches.map(\.id))
        let others = ItemSearch.filter(model.logins, query: query).filter { !known.contains($0.id) }
        if let service = model.services.first, !matches.isEmpty {
            StadeSectionLabel(model.strings(.autofillMatches, LoginMatcher.displayName(service)))
            rows(matches)
        }
        if !others.isEmpty {
            StadeSectionLabel(model.strings(.autofillOthers))
            rows(others)
        }
        if matches.isEmpty, others.isEmpty {
            StadeEmptyState(
                systemImage: "magnifyingglass",
                title: model.strings(model.logins.isEmpty ? .autofillEmpty : .noResults), message: query
            )
        }
    }

    private func rows(_ items: [VaultItem]) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            RowButton(
                title: item.displayTitle, subtitle: item.subtitle, systemImage: item.type.symbol,
                position: .at(index, of: items.count)
            ) {
                if let credential = model.credential(for: item) { choose(credential) }
            } trailing: { Chevron() }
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
