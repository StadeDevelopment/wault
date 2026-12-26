import StadeUI
import SwiftUI
import WaultKit

struct ItemDetailScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var editor: EditorRequest?
    @State private var confirmsDelete = false
    let id: String

    var body: some View {
        Group {
            if let item = model.snapshot.items.first(where: { $0.id == id }) {
                Screen { ItemFields(item: item) }
                    .navigationTitle(item.displayTitle)
                    .toolbar { toolbar(item) }
                    .sheet(item: $editor) { ItemEditor(request: $0) }
                    .alert(model.strings(.deleteItemTitle), isPresented: $confirmsDelete) {
                        Button(model.strings(.delete), role: .destructive) { delete() }
                        Button(model.strings(.cancel), role: .cancel) {}
                    } message: {
                        Text(model.strings(.deleteItemBody))
                    }
            } else {
                Color.clear
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    @ToolbarContentBuilder private func toolbar(_ item: VaultItem) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                Task { await model.perform { try await $0.setFavorite(item.id, !item.favorite) } }
            } label: {
                Image(systemName: item.favorite ? "star.fill" : "star")
            }
            .accessibilityLabel(model.strings(item.favorite ? .removeFromFavorites : .addToFavorites))
            .accessibilityIdentifier("favorite")
            Button { editor = EditorRequest(item: item, type: item.type, folderId: item.folderId) } label: {
                Image(systemName: "pencil")
            }
            .accessibilityLabel(model.strings(.edit))
            .accessibilityIdentifier("edit")
            Button(role: .destructive) { confirmsDelete = true } label: { Image(systemName: "trash") }
                .accessibilityLabel(model.strings(.delete))
                .accessibilityIdentifier("delete")
        }
    }

    private func delete() {
        Task {
            if await model.perform({ try await $0.deleteItem(id); return true }) == true { dismiss() }
        }
    }
}

private struct FieldValue: Identifiable {
    let title: String
    let value: String
    var secret = false
    var monospaced = false
    var id: String { title }
}

private struct ItemFields: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem

    var body: some View {
        if let totp {
            TotpRow(title: model.strings(.fieldTotp), secret: totp).padding(.top, 12)
        }
        let visible = fields.filter { !$0.value.isBlank }
        if !visible.isEmpty {
            StadeSectionLabel(model.strings(item.type.label))
            rows(visible)
        }
        if case .login(let login) = item.content, !login.password.isBlank {
            StrengthView(entropyBits: StrengthMeter.evaluate(login.password).entropyBits)
                .padding(.horizontal, 12)
                .padding(.top, 12)
        }
        if !item.content.notes.isBlank {
            StadeSectionLabel(model.strings(.fieldNotes))
            rows([FieldValue(title: model.strings(.fieldNotes), value: item.content.notes)])
        }
        if !item.content.customFields.isEmpty {
            StadeSectionLabel(model.strings(.customFields))
            ForEach(Array(item.content.customFields.enumerated()), id: \.offset) { index, field in
                ValueRow(
                    field: FieldValue(title: field.name, value: field.value, secret: field.concealed),
                    position: .at(index, of: item.content.customFields.count)
                )
            }
        }
        if case .login(let login) = item.content, !login.passwordHistory.isEmpty {
            StadeSectionLabel(model.strings(.passwordHistory))
            ForEach(Array(login.passwordHistory.enumerated()), id: \.offset) { index, entry in
                ValueRow(
                    field: FieldValue(
                        title: Date(timeIntervalSince1970: Double(entry.replacedAt) / 1000)
                            .formatted(.dateTime.day().month().year().hour().minute().locale(model.language.locale)),
                        value: entry.password, secret: true, monospaced: true
                    ),
                    position: .at(index, of: login.passwordHistory.count)
                )
            }
        }
    }

    private func rows(_ fields: [FieldValue]) -> some View {
        ForEach(Array(fields.enumerated()), id: \.offset) { index, field in
            ValueRow(field: field, position: .at(index, of: fields.count))
        }
    }

    private var totp: TotpSecret? {
        switch item.content {
        case .login(let login): login.totp
        case .authenticator(let code): code.secret
        default: nil
        }
    }

    private var fields: [FieldValue] {
        let text = model.strings
        switch item.content {
        case .login(let login):
            return [
                FieldValue(title: text(.fieldUsername), value: login.username),
                FieldValue(title: text(.fieldPassword), value: login.password, secret: true, monospaced: true)
            ] + login.uris.map { FieldValue(title: text(.fieldWebsite), value: $0.uri) }
        case .card(let card):
            let expiry = [card.expiryMonth.map { String(format: "%02d", $0) }, card.expiryYear.map(String.init)]
                .compactMap(\.self).joined(separator: "/")
            return [
                FieldValue(title: text(.fieldCardholder), value: card.cardholderName),
                FieldValue(title: text(.fieldCardNumber), value: card.number, secret: true, monospaced: true),
                FieldValue(title: text(.cardBrand), value: card.brand),
                FieldValue(title: text(.fieldExpiry), value: expiry),
                FieldValue(title: text(.fieldSecurityCode), value: card.securityCode, secret: true, monospaced: true)
            ]
        case .identity(let identity):
            return IdentityField.allCases.map {
                FieldValue(title: text($0.label), value: identity[keyPath: $0.path], secret: $0.isSecret)
            }
        case .sshKey(let key):
            return [
                FieldValue(title: text(.sshPrivateKey), value: key.privateKey, secret: true, monospaced: true),
                FieldValue(title: text(.sshPublicKey), value: key.publicKey, monospaced: true),
                FieldValue(title: text(.sshFingerprint), value: key.fingerprint, monospaced: true)
            ]
        case .authenticator(let code):
            return [
                FieldValue(title: text(.authenticatorIssuer), value: code.secret.issuer),
                FieldValue(title: text(.fieldUsername), value: code.secret.account)
            ]
        case .note: return []
        }
    }
}

private struct ValueRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var revealed = false
    let field: FieldValue
    let position: GroupPosition

    var body: some View {
        StadeRow(title: hidden ? "••••••••••" : field.value, subtitle: field.title, position: position) {
            HStack(spacing: 0) {
                if field.secret {
                    iconButton(revealed ? "eye.slash" : "eye", revealed ? .hidePassword : .revealPassword) { revealed.toggle() }
                }
                iconButton("doc.on.doc", .copy) { model.copy(field.value, sensitive: true) }
            }
        }
        .fontDesign(field.monospaced && !hidden ? .monospaced : .default)
    }

    private var hidden: Bool { field.secret && !revealed }

    private func iconButton(_ symbol: String, _ label: TextKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.onSurfaceVariant.color)
        .accessibilityLabel("\(model.strings(label)), \(field.title)")
        .accessibilityIdentifier("\(label.rawValue).\(field.title)")
    }
}

struct TotpRow: View {
    @Environment(AppModel.self) private var model
    let title: String
    var subtitle: String?
    let secret: TotpSecret
    var position = GroupPosition.single

    var body: some View {
        TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 1)) { timeline in
            let code = Totp.generate(secret, nowMillis: Int64(timeline.date.timeIntervalSince1970 * 1000))
            Button { if let code { model.copy(code.code) } } label: {
                StadeRow(title: code?.grouped ?? "—", subtitle: subtitle ?? title, position: position) {
                    if let code { StadeCountdown(remaining: code.secondsRemaining, period: code.periodSeconds) }
                }
                .monospacedDigit()
            }
            .buttonStyle(StadePressStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(subtitle ?? title)
            .accessibilityValue(code.map { "\($0.code), \(model.strings(.secondsLeft, $0.secondsRemaining))" } ?? "")
            .accessibilityHint(model.strings(.copy))
            .accessibilityIdentifier("totp")
        }
    }
}

extension TotpCode {
    var grouped: String {
        let half = code.count / 2
        return code.count == 7 ? code : code.prefix(half) + " " + code.suffix(code.count - half)
    }
}

enum IdentityField: String, CaseIterable {
    case firstName, lastName, email, phone, addressLine1, addressLine2, city, postalCode, country, nationalId, passportNumber

    var path: WritableKeyPath<IdentityContent, String> {
        switch self {
        case .firstName: \.firstName
        case .lastName: \.lastName
        case .email: \.email
        case .phone: \.phone
        case .addressLine1: \.addressLine1
        case .addressLine2: \.addressLine2
        case .city: \.city
        case .postalCode: \.postalCode
        case .country: \.country
        case .nationalId: \.nationalId
        case .passportNumber: \.passportNumber
        }
    }

    var label: TextKey {
        switch self {
        case .firstName: .identityFirstName
        case .lastName: .identityLastName
        case .email: .identityEmail
        case .phone: .identityPhone
        case .addressLine1: .identityAddressLine1
        case .addressLine2: .identityAddressLine2
        case .city: .identityCity
        case .postalCode: .identityPostalCode
        case .country: .identityCountry
        case .nationalId: .identityNationalId
        case .passportNumber: .identityPassportNumber
        }
    }

    var isSecret: Bool { self == .nationalId || self == .passportNumber }

    var keyboard: UIKeyboardType {
        switch self {
        case .email: .emailAddress
        case .phone: .phonePad
        default: .default
        }
    }
}
