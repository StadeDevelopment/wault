import StadeUI
import SwiftUI
import WaultKit

struct AuthenticatorScreen: View {
    private struct Entry: Identifiable {
        let id: String
        let label: String
        let secret: TotpSecret
    }

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var imports = false

    private var entries: [Entry] {
        model.snapshot.items.compactMap { item in
            let secret: TotpSecret? = switch item.content {
            case .authenticator(let content): content.secret
            case .login(let login): login.totp
            default: nil
            }
            return secret.map { Entry(id: item.id, label: item.title.isBlankOr($0.issuer), secret: $0) }
        }
        .sorted { $0.label.lowercased() < $1.label.lowercased() }
    }

    var body: some View {
        let entries = entries
        VStack(spacing: 0) {
            TitleRow(title: model.strings(.tabAuthenticator)) {
                CircleIconButton(icon: .qrCodeScanner, label: model.strings(.authenticatorImport), identifier: "importCodes") { imports = true }
                CircleIconButton(icon: .add, label: model.strings(.newAuthenticator), identifier: "addCode") {
                    model.open(.edit(EditorRequest(type: .authenticator)))
                }
            }
            .frame(maxWidth: 672)
            if entries.isEmpty { empty } else {
                Page {
                    TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 1)) { timeline in
                        RowGroup {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                CodeRow(
                                    label: entry.label, secret: entry.secret, date: timeline.date, position: .at(index, of: entries.count)
                                ) { model.open(.item(entry.id)) }
                            }
                        }
                    }
                }
                .clipped()
            }
        }
        .dialog(isPresented: $imports) { CodeImportDialog(isPresented: $imports) }
    }

    private var empty: some View {
        VStack(spacing: 0) {
            Text(model.strings(.authenticatorEmptyTitle)).typography(.titleMedium)
            Text(model.strings(.authenticatorEmptyBody))
                .typography(.bodyMedium)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .padding(.top, 8)
            Button(model.strings(.authenticatorImport)) { imports = true }.buttonStyle(.action()).padding(.top, 20)
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct CodeRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let label: String
    let secret: TotpSecret
    let date: Date
    let position: GroupPosition
    let open: () -> Void

    var body: some View {
        let code = Totp.generate(secret, nowMillis: Int64(date.timeIntervalSince1970 * 1000))
        Button(action: open) {
            RowContent(title: code?.code.chunked(3) ?? "—", subtitle: label) {
                if let code { ring(code).padding(.trailing, 48 - 6) }
            }
        }
        .buttonStyle(RowPressStyle(position: position))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(label)
        .accessibilityValue(code.map { "\($0.code), \(model.strings(.secondsLeft, $0.secondsRemaining))" } ?? "")
        .accessibilityIdentifier("totp")
        .overlay(alignment: .trailing) {
            if let code {
                PlainIconButton(icon: .contentCopy, label: "\(model.strings(.copy)), \(label)", identifier: "copy.\(label)") {
                    model.copy(code.code)
                }
                .padding(.trailing, 10)
            }
        }
    }

    private func ring(_ code: TotpCode) -> some View {
        let tint = code.secondsRemaining <= 5 ? StadeSignal.critical : palette.primary.color
        let progress = min(max(Double(code.secondsRemaining) / Double(max(code.periodSeconds, 1)), 0), 1)
        return ZStack {
            Circle().stroke(tint.opacity(0.2), lineWidth: 3)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.4), value: progress)
            Text(verbatim: String(code.secondsRemaining))
                .typography(.labelSmall)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .foregroundStyle(tint)
                .padding(6)
        }
        .frame(width: 34, height: 34)
    }
}

struct GeneratorScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var usesPhrase = false
    @State private var password = PasswordRecipe()
    @State private var phrase = PassphraseRecipe()
    @State private var generated = Self.generate(usesPhrase: false, password: PasswordRecipe(), phrase: PassphraseRecipe())

    private var entropy: Double { generated.isEmpty ? 0 : usesPhrase ? phrase.entropyBits : password.entropyBits }

    var body: some View {
        Page(inset: 20) {
            Text(model.strings(.generatorTitle)).typography(.titleLarge).accessibilityAddTraits(.isHeader).padding(.top, 20)
            SegmentedChoice(
                options: [
                    (false, model.strings(.generatorPassword), "generatorPassword"),
                    (true, model.strings(.generatorPassphrase), "generatorPassphrase")
                ],
                selection: $usesPhrase
            )
            .padding(.top, 14)
            output.padding(.top, 18)
            StrengthBar(entropyBits: entropy).padding(.top, 12)
            HStack(spacing: 12) {
                Button(model.strings(.copy)) { model.copy(generated) }
                    .buttonStyle(.action(.filled, fills: true, height: 52))
                    .disabled(generated.isEmpty)
                    .accessibilityIdentifier("copyGenerated")
                Button(action: generate) {
                    Icon(.refresh, size: 22)
                        .foregroundStyle(palette.onSecondaryContainer.color)
                        .frame(width: 52, height: 52)
                        .background(palette.secondaryContainer.color, in: Circle())
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityLabel(model.strings(.regenerate))
                .accessibilityIdentifier("regenerate")
            }
            .padding(.top, 16)
            if usesPhrase { phraseOptions } else { passwordOptions }
        }
        .onChange(of: usesPhrase) { generate() }
        .onChange(of: password) { generate() }
        .onChange(of: phrase) { generate() }
    }

    private var output: some View {
        Text(generated.isEmpty ? model.strings(.generatorNoCharacterSets) : generated)
            .typography(generated.isEmpty ? .bodyMedium : .titleMedium, design: generated.isEmpty ? .default : .monospaced)
            .foregroundStyle(generated.isEmpty ? palette.error.color : palette.onBackground.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 16))
            .accessibilityElement()
            .accessibilityLabel(
                model.strings(generated.isEmpty ? .generatorNoCharacterSets : usesPhrase ? .generatorPassphrase : .generatorPassword)
            )
            .accessibilityValue(usesPhrase ? generated : generated.spelled)
            .accessibilityIdentifier("generated")
    }

    @ViewBuilder private var passwordOptions: some View {
        length(.generatorLength, $password.length, 8...64)
        SwitchLine(title: model.strings(.generatorLowercase), isOn: $password.lowercase)
        SwitchLine(title: model.strings(.generatorUppercase), isOn: $password.uppercase)
        SwitchLine(title: model.strings(.generatorDigits), isOn: $password.digits)
        SwitchLine(title: model.strings(.generatorSymbols), isOn: $password.symbols)
        SwitchLine(title: model.strings(.generatorExcludeAmbiguous), isOn: $password.excludeAmbiguous)
    }

    @ViewBuilder private var phraseOptions: some View {
        length(.generatorWords, $phrase.words, 6...16)
        SwitchLine(title: model.strings(.generatorCapitalize), isOn: $phrase.capitalize)
        SwitchLine(title: model.strings(.generatorIncludeNumber), isOn: $phrase.includeNumber)
    }

    @ViewBuilder private func length(_ title: TextKey, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        Text(verbatim: "\(model.strings(title)): \(value.wrappedValue)")
            .typography(.labelLarge)
            .accessibilityHidden(true)
            .padding(.top, 24)
        StepSlider(title: model.strings(title), value: value, range: range)
    }

    private func generate() {
        generated = Self.generate(usesPhrase: usesPhrase, password: password, phrase: phrase)
    }

    private static func generate(usesPhrase: Bool, password: PasswordRecipe, phrase: PassphraseRecipe) -> String {
        let generator = PasswordGenerator()
        return (try? usesPhrase ? generator.passphrase(phrase) : generator.password(password)) ?? ""
    }
}

struct HealthScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette

    var body: some View {
        let report = VaultHealth.analyze(model.snapshot.items, nowMillis: Int64(Date().timeIntervalSince1970 * 1000))
        Page(inset: 20) {
            HStack {
                Text(model.strings(.healthTitle)).typography(.headlineSmall).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(model.strings(.healthScore, report.score))
                    .typography(.headlineSmall)
                    .monospacedDigit()
                    .foregroundStyle(tint(report.score))
                    .accessibilityIdentifier("healthScore")
            }
            .padding(.top, 20)
            Text(model.strings.plural(.itemCount, report.totalLogins))
                .typography(.bodySmall)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .padding(.top, 4)
                .padding(.bottom, 20)
            if !report.reuseGroups.isEmpty {
                title(.healthReused).padding(.vertical, 8)
                VStack(spacing: 8) { ForEach(report.reuseGroups) { ReuseGroupCard(group: $0) } }.padding(.bottom, 16)
            }
            if report.findings.isEmpty {
                Text(model.strings(.healthAllClear))
                    .typography(.bodyMedium)
                    .foregroundStyle(palette.onSurfaceVariant.color)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
            }
            ForEach(HealthIssue.allCases.filter { $0 != .reused }, id: \.self) { issue in
                let findings = report.findings(issue)
                if !findings.isEmpty {
                    Rectangle().fill(palette.outlineVariant.color).frame(height: 1)
                    title(issue.label).padding(.top, 16).padding(.bottom, 4)
                    ForEach(findings, id: \.self) { finding in item(finding) }
                }
            }
        }
    }

    private func title(_ key: TextKey) -> some View {
        Text(model.strings(key)).typography(.titleSmall).accessibilityAddTraits(.isHeader)
    }

    private func item(_ finding: HealthFinding) -> some View {
        Button { model.open(.item(finding.itemId)) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title.isBlankOr(String(finding.itemId.prefix(8)))).typography(.bodyLarge)
                if let detail = detail(finding) {
                    Text(detail).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.97))
    }

    private func detail(_ finding: HealthFinding) -> String? {
        switch finding.issue {
        case .old: model.strings(.healthOldDetail, finding.detail)
        case .weak: finding.detail.split(separator: " ").first.flatMap { Int($0) }.map { model.strings(.entropyBits, $0) }
        case .expiringCard: finding.detail
        case .missingTotp, .reused: nil
        }
    }

    private func tint(_ score: Int) -> Color {
        switch score {
        case 85...: StadeSignal.excellent
        case 65...: StadeSignal.strong
        case 45...: StadeSignal.fair
        case 25...: StadeSignal.weak
        default: StadeSignal.critical
        }
    }
}

private struct ReuseGroupCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var isExpanded = false
    let group: ReuseGroup

    var body: some View {
        VStack(spacing: 0) {
            Button { withAnimation(.easeInOut(duration: 0.25)) { isExpanded.toggle() } } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.strings.plural(.healthReuseGroup, group.members.count)).typography(.titleMedium)
                        Text(model.strings(.healthReuseGroupBody)).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Icon(.expandMore).foregroundStyle(palette.onSurfaceVariant.color).rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(model.strings(isExpanded ? .openSourceLicensesExpanded : .openSourceLicensesCollapsed))
            .accessibilityIdentifier("reuseGroup")
            if isExpanded {
                VStack(spacing: 0) {
                    ForEach(group.members) { member in
                        Button { model.open(.item(member.id)) } label: {
                            HStack {
                                Text(member.title).typography(.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
                                Chevron()
                            }
                            .padding(.leading, 16)
                            .padding(.trailing, 12)
                            .padding(.vertical, 10)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 6)
            }
        }
        .background(palette.surfaceContainer.color, in: RoundedRectangle(cornerRadius: 18))
        .clipShape(RoundedRectangle(cornerRadius: 18))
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
}
