import StadeUI
import SwiftUI
import WaultKit

struct ItemDetailScreen: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsDelete = false
    let id: String

    var body: some View {
        if let item = model.snapshot.items.first(where: { $0.id == id }) {
            Page(inset: 0) {
                TitleRow(title: item.displayTitle, onBack: model.back) {
                    CircleIconButton(
                        icon: item.favorite ? .star : .starBorder,
                        label: model.strings(item.favorite ? .removeFromFavorites : .addToFavorites), identifier: "favorite",
                        tint: item.favorite ? StadeSignal.favorite : nil
                    ) {
                        Task { await model.perform { try await $0.setFavorite(item.id, !item.favorite) } }
                    }
                    folderMenu(item)
                }
                VStack(alignment: .leading, spacing: 0) {
                    ItemFields(item: item)
                    HStack(spacing: 12) {
                        Button(model.strings(.delete)) { confirmsDelete = true }
                            .buttonStyle(.action(.outlinedDestructive, fills: true, height: 52))
                            .accessibilityIdentifier("delete")
                        Button(model.strings(.edit)) { model.push(.edit(EditorRequest(itemId: item.id, type: item.type))) }
                            .buttonStyle(.action(.filled, fills: true, height: 52))
                            .accessibilityIdentifier("edit")
                    }
                    .padding(.top, 32)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 4)
            }
            .confirmation(
                model.strings(.deleteItemTitle), message: model.strings(.deleteItemBody), isPresented: $confirmsDelete,
                confirm: model.strings(.delete), action: delete
            )
        } else {
            Color.clear.onAppear { model.back() }
        }
    }

    private func folderMenu(_ item: VaultItem) -> some View {
        let folders = model.snapshot.folders
        let current = folders.first { $0.id == item.folderId }?.id
        return Menu {
            Picker(model.strings(.folders), selection: Binding { current } set: { folderId in
                Task { await model.perform { try await $0.moveItem(item.id, toFolder: folderId) } }
            }) {
                Text(model.strings(.noFolder)).tag(String?.none)
                ForEach(folders) { Text($0.name).tag(String?.some($0.id)) }
            }
        } label: {
            CircleIcon(icon: .folder)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(model.strings(.folders))
        .accessibilityValue(folders.first { $0.id == current }?.name ?? model.strings(.noFolder))
        .accessibilityIdentifier("folderMenu")
    }

    private func delete() {
        Task {
            if await model.perform({ try await $0.deleteItem(id); return true }) == true { model.path.removeAll { $0 == .item(id) } }
        }
    }
}

private struct ItemFields: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var revealed = false
    let item: VaultItem

    var body: some View {
        content
        ForEach(Array(item.content.customFields.enumerated()), id: \.offset) { _, field in
            value(field.name, field.value, secret: field.concealed)
        }
        if !item.content.notes.isBlank {
            VStack(alignment: .leading, spacing: 0) {
                Text(model.strings(.fieldNotes)).typography(.labelMedium).accessibilityAddTraits(.isHeader)
                Text(item.content.notes).typography(.bodyMedium).textSelection(.enabled)
            }
            .padding(.top, 16)
        }
        if case .login(let login) = item.content, !login.passwordHistory.isEmpty {
            Color.clear.frame(height: 16)
            ForEach(Array(login.passwordHistory.enumerated()), id: \.offset) { index, entry in
                let moment = Date(timeIntervalSince1970: Double(entry.replacedAt) / 1000)
                    .formatted(.dateTime.day().month().year().hour().minute().locale(model.language.locale))
                value(index == 0 ? model.strings(.passwordHistory) + " • " + moment : moment, entry.password, secret: true)
            }
        }
    }

    @ViewBuilder private var content: some View {
        let text = model.strings
        switch item.content {
        case .login(let login):
            value(text(.fieldUsername), login.username)
            value(text(.fieldPassword), login.password, secret: true)
            if !login.password.isBlank { StrengthBar(password: login.password).padding(.top, 8) }
            if let secret = login.totp { TotpField(secret: secret).padding(.top, 16) }
            ForEach(Array(login.uris.enumerated()), id: \.offset) { _, uri in value(text(.fieldWebsite), uri.uri) }
        case .card(let card):
            value(text(.fieldCardholder), card.cardholderName)
            value(text(.fieldCardNumber), card.number, secret: true)
            value(text(.cardBrand), card.brand)
            value(text(.fieldExpiry), [card.expiryMonth, card.expiryYear].compactMap { $0.map(String.init) }.joined(separator: "/"))
            value(text(.fieldSecurityCode), card.securityCode, secret: true)
        case .identity(let identity):
            ForEach(IdentityField.allCases, id: \.self) { field in
                value(text(field.label), identity[keyPath: field.path], secret: field.isSecret)
            }
        case .sshKey(let key):
            value(text(.sshFingerprint), key.fingerprint)
            value(text(.sshPublicKey), key.publicKey)
            value(text(.sshPrivateKey), key.privateKey, secret: true)
        case .authenticator(let code):
            TotpField(secret: code.secret)
            value(text(.authenticatorIssuer), code.secret.issuer)
            value(text(.fieldUsername), code.secret.account)
        case .note: EmptyView()
        }
    }

    @ViewBuilder private func value(_ title: String, _ value: String, secret: Bool = false) -> some View {
        if !value.isBlank {
            FieldCard(title: title) {
                let isHidden = secret && !revealed
                Text(isHidden ? String(repeating: "•", count: min(value.count, 24)) : value)
                    .typography(.bodyLarge, design: secret ? .monospaced : .default)
                    .lineLimit(isHidden ? 1 : nil)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(title)
                    .accessibilityValue(isHidden ? "" : value)
                if secret {
                    let action = revealed ? TextKey.hidePassword : .revealPassword
                    PlainIconButton(
                        icon: revealed ? .visibilityOff : .visibility, label: "\(model.strings(action)), \(title)",
                        identifier: "\(action.rawValue).\(title)"
                    ) { revealed.toggle() }
                }
                PlainIconButton(icon: .contentCopy, label: "\(model.strings(.copy)), \(title)", identifier: "copy.\(title)") {
                    model.copy(value)
                }
            }
        }
    }
}

private struct FieldCard<Content: View>: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .typography(.labelMedium)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .padding(.leading, 4)
                .accessibilityHidden(true)
            HStack(spacing: 0) { content }
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .padding(.vertical, 6)
                .background(palette.surfaceContainer.color, in: RoundedRectangle(cornerRadius: 18))
        }
        .padding(.vertical, 8)
    }
}

private struct TotpField: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let secret: TotpSecret

    var body: some View {
        let title = model.strings(.fieldTotp)
        TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 1)) { timeline in
            let code = Totp.generate(secret, nowMillis: Int64(timeline.date.timeIntervalSince1970 * 1000))
            FieldCard(title: title) {
                Text(code?.code.chunked(3) ?? "—")
                    .typography(.titleMedium, design: .monospaced)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(title)
                    .accessibilityValue(code.map { "\($0.code), \(model.strings(.secondsLeft, $0.secondsRemaining))" } ?? "")
                    .accessibilityIdentifier("totp")
                if let code {
                    Text(verbatim: "\(code.secondsRemaining)s")
                        .typography(.labelMedium)
                        .monospacedDigit()
                        .foregroundStyle(palette.onSurfaceVariant.color)
                        .accessibilityHidden(true)
                    PlainIconButton(icon: .contentCopy, label: "\(model.strings(.copy)), \(title)", identifier: "copy.\(title)") {
                        model.copy(code.code)
                    }
                }
            }
        }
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
