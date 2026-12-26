import StadeUI
import SwiftUI
import WaultKit

struct AuthenticatorScreen: View {
    @Environment(AppModel.self) private var model
    @State private var editor: EditorRequest?
    @State private var importing = false
    @State private var scanning = false

    private var codes: [(item: VaultItem, secret: TotpSecret)] {
        model.snapshot.items.compactMap { item in
            switch item.content {
            case .authenticator(let content): (item, content.secret)
            case .login(let login): login.totp.map { (item, $0) }
            default: nil
            }
        }
    }

    var body: some View {
        NavigationStack {
            Screen {
                if codes.isEmpty {
                    StadeEmptyState(
                        systemImage: "shield", title: model.strings(.authenticatorEmptyTitle), message: model.strings(.authenticatorEmptyBody)
                    )
                    VStack(spacing: 12) {
                        Button { scanning = true } label: { Label(model.strings(.scanQr), systemImage: "qrcode.viewfinder") }
                        Button(model.strings(.authenticatorImport)) { importing = true }
                    }
                    .buttonStyle(StadeFilledButtonStyle(.tonal))
                } else {
                    ForEach(Array(codes.enumerated()), id: \.element.item.id) { index, entry in
                        TotpRow(
                            title: entry.item.displayTitle,
                            subtitle: [entry.item.displayTitle, entry.secret.account]
                                .filter { !$0.isBlank }
                                .reduce(into: [String]()) { names, name in
                                    if !names.contains(where: { $0.contains(name) }) { names.append(name) }
                                }
                                .joined(separator: " • "),
                            secret: entry.secret,
                            position: .at(index, of: codes.count)
                        )
                    }
                }
            }
            .navigationTitle(model.strings(.tabAuthenticator))
            .toolbar {
                Menu {
                    Button { scanning = true } label: { Label(model.strings(.scanQr), systemImage: "qrcode.viewfinder") }
                    Button { editor = EditorRequest(type: .authenticator) } label: {
                        Label(model.strings(.newAuthenticator), systemImage: "plus")
                    }
                    Button { importing = true } label: {
                        Label(model.strings(.authenticatorImport), systemImage: "square.and.arrow.down")
                    }
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel(model.strings(.addItem))
                    .accessibilityIdentifier("addCode")
            }
        }
        .sheet(item: $editor) { ItemEditor(request: $0) }
        .sheet(isPresented: $importing) { CodeImportSheet() }
        .sheet(isPresented: $scanning) { CodeImportSheet(startsScanning: true) }
    }
}

struct GeneratorScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            Screen { GeneratorPanel { _ in EmptyView() } }
                .navigationTitle(model.strings(.tabGenerator))
        }
    }
}

struct GeneratorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onUse: (String) -> Void

    var body: some View {
        NavigationStack {
            Screen {
                GeneratorPanel { generated in
                    Button(model.strings(.usePassword)) {
                        onUse(generated)
                        dismiss()
                    }
                    .buttonStyle(StadeFilledButtonStyle())
                    .accessibilityIdentifier("useGenerated")
                }
            }
            .navigationTitle(model.strings(.tabGenerator))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(model.strings(.cancel)) { dismiss() } }
            }
        }
    }
}

private struct GeneratorPanel<Action: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var usesPhrase = false
    @State private var password = PasswordRecipe()
    @State private var phrase = PassphraseRecipe()
    @State private var generated = ""
    @ViewBuilder let action: (String) -> Action

    private var entropy: Double { usesPhrase ? phrase.entropyBits : password.entropyBits }

    var body: some View {
        VStack(spacing: 12) {
            Text(generated.isEmpty ? model.strings(.generatorNoCharacterSets) : generated)
                .font(generated.isEmpty ? StadeFont.body : .title3.monospaced())
                .frame(maxWidth: .infinity, minHeight: 88)
                .padding(20)
                .background(palette.surfaceContainer.color, in: RoundedRectangle(cornerRadius: StadeRadius.large, style: .continuous))
                .accessibilityLabel(model.strings(generated.isEmpty ? .generatorNoCharacterSets : usesPhrase ? .generatorPassphrase : .generatorPassword))
                .accessibilityValue(usesPhrase ? generated : generated.map(String.init).joined(separator: " "))
                .accessibilityIdentifier("generated")
            StrengthView(entropyBits: generated.isEmpty ? 0 : entropy).padding(.horizontal, 12)
            ViewThatFits(in: .horizontal) {
                HStack { actions }
                VStack { actions }
            }
            if !generated.isEmpty { action(generated) }
            Picker(model.strings(.tabGenerator), selection: $usesPhrase) {
                Text(model.strings(.generatorPassword)).tag(false)
                Text(model.strings(.generatorPassphrase)).tag(true)
            }
            .pickerStyle(.segmented)
            if usesPhrase { phraseOptions } else { passwordOptions }
        }
        .padding(.top, 12)
        .onAppear { if generated.isEmpty { generate() } }
        .onChange(of: usesPhrase) { generate() }
        .onChange(of: password) { generate() }
        .onChange(of: phrase) { generate() }
        .sensoryFeedback(.selection, trigger: generated)
    }

    private var passwordOptions: some View {
        VStack(spacing: 2) {
            slider(.generatorLength, $password.length, 8...64)
            toggle(.generatorUppercase, $password.uppercase, .middle)
            toggle(.generatorLowercase, $password.lowercase, .middle)
            toggle(.generatorDigits, $password.digits, .middle)
            toggle(.generatorSymbols, $password.symbols, .middle)
            toggle(.generatorExcludeAmbiguous, $password.excludeAmbiguous, .bottom)
        }
    }

    @ViewBuilder private var actions: some View {
        Button { generate() } label: { Label(model.strings(.regenerate), systemImage: "arrow.clockwise") }
            .buttonStyle(StadeFilledButtonStyle(.tonal))
        Button { model.copy(generated) } label: { Label(model.strings(.copy), systemImage: "doc.on.doc") }
            .buttonStyle(StadeFilledButtonStyle(.tonal))
            .disabled(generated.isEmpty)
    }

    private var phraseOptions: some View {
        VStack(spacing: 2) {
            slider(.generatorWords, $phrase.words, 6...16)
            toggle(.generatorCapitalize, $phrase.capitalize, .middle)
            toggle(.generatorIncludeNumber, $phrase.includeNumber, .bottom)
        }
    }

    private func slider(_ title: TextKey, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        let number = Binding { Double(value.wrappedValue) } set: { value.wrappedValue = Int($0.rounded()) }
        return VStack(alignment: .leading) {
            HStack {
                Text(model.strings(title)).font(StadeFont.titleMedium)
                Spacer()
                Text(String(value.wrappedValue)).monospacedDigit()
            }
            .accessibilityHidden(true)
            Slider(value: number, in: Double(range.lowerBound)...Double(range.upperBound), step: 1)
                .accessibilityLabel(model.strings(title))
                .accessibilityValue(String(value.wrappedValue))
        }
        .padding(16)
        .background(
            palette.surfaceContainer.color,
            in: UnevenRoundedRectangle(
                topLeadingRadius: StadeRadius.large, bottomLeadingRadius: StadeRadius.connected,
                bottomTrailingRadius: StadeRadius.connected, topTrailingRadius: StadeRadius.large
            )
        )
    }

    private func toggle(_ title: TextKey, _ value: Binding<Bool>, _ position: GroupPosition) -> some View {
        ToggleRow(title: model.strings(title), isOn: value, position: position)
    }

    private func generate() {
        let generator = PasswordGenerator()
        generated = (try? usesPhrase ? generator.passphrase(phrase) : generator.password(password)) ?? ""
    }
}

struct ToggleRow: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    var subtitle: String?
    var systemImage: String?
    @Binding var isOn: Bool
    var position = GroupPosition.single
    var identifier: String?

    var body: some View {
        StadeRow(title: title, subtitle: subtitle, systemImage: systemImage, position: position) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(StadeSignal.excellent)
                .accessibilityIdentifier(identifier ?? title)
        }
    }
}

struct HealthScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let report = VaultHealth.analyze(model.snapshot.items, nowMillis: Int64(Date().timeIntervalSince1970 * 1000))
        NavigationStack {
            Screen {
                VStack(spacing: 12) {
                    Text(model.strings(.healthScore, report.score)).font(.largeTitle.weight(.semibold)).monospacedDigit()
                    StadeMeter(
                        fraction: Double(report.score) / 100, tint: tint(report.score),
                        label: model.strings(.healthTitle), detail: model.strings.plural(.itemCount, report.totalLogins)
                    )
                }
                .padding(.vertical, 20)
                .padding(.horizontal, 12)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("healthScore")
                if report.findings.isEmpty {
                    StadeEmptyState(systemImage: "checkmark.shield", title: model.strings(.healthAllClear), message: "")
                }
                ForEach(HealthIssue.allCases, id: \.self) { issue in
                    let findings = report.findings(issue)
                    if !findings.isEmpty {
                        StadeSectionLabel(model.strings(issue.label))
                        ForEach(Array(findings.enumerated()), id: \.element) { index, finding in
                            NavigationLink(value: finding.itemId) {
                                StadeRow(
                                    title: finding.title.isBlankOr(String(finding.itemId.prefix(8))),
                                    subtitle: detail(finding), systemImage: issue.symbol, position: .at(index, of: findings.count)
                                ) { Chevron() }
                            }
                            .buttonStyle(StadePressStyle())
                        }
                    }
                }
            }
            .navigationTitle(model.strings(.healthTitle))
            .navigationDestination(for: String.self) { ItemDetailScreen(id: $0) }
        }
    }

    private func detail(_ finding: HealthFinding) -> String? {
        switch finding.issue {
        case .reused: model.strings(.healthReusedDetail, finding.detail)
        case .old: model.strings(.healthOldDetail, finding.detail)
        case .weak: finding.detail.split(separator: " ").first.flatMap { Int($0) }.map { model.strings(.entropyBits, $0) }
        case .expiringCard: finding.detail
        case .missingTotp: nil
        }
    }

    private func tint(_ score: Int) -> Color {
        switch score {
        case ..<40: StadeSignal.critical
        case ..<60: StadeSignal.weak
        case ..<80: StadeSignal.fair
        default: StadeSignal.excellent
        }
    }
}

private extension HealthIssue {
    var label: TextKey {
        switch self {
        case .reused: .healthReused
        case .weak: .healthWeak
        case .old: .healthOld
        case .missingTotp: .healthMissingTotp
        case .expiringCard: .healthExpiringCard
        }
    }

    var symbol: String {
        switch self {
        case .reused: "doc.on.doc.fill"
        case .weak: "exclamationmark.triangle.fill"
        case .old: "clock.fill"
        case .missingTotp: "shield.slash.fill"
        case .expiringCard: "creditcard.fill"
        }
    }
}
