import StadeUI
import SwiftUI
import WaultKit

struct ItemEditScreen: View {
    @Environment(AppModel.self) private var model
    @State private var draft: ItemDraft?
    @State private var original: ItemDraft?
    @State private var saving = false
    let request: EditorRequest

    var body: some View {
        VStack(spacing: 0) {
            TopBar(title: model.strings(request.itemId == nil ? .addItem : .edit), onBack: model.back) {
                Button(model.strings(.save), action: save)
                    .disabled(draft?.isValid != true || saving)
                    .accessibilityIdentifier("save")
            }
            Page(inset: 20) {
                if let draft = Binding($draft) { ItemForm(draft: draft).padding(.top, 4) }
            }
        }
        .onAppear(perform: load)
        .onChange(of: draft) { model.holdsEdits = draft != original }
        .onDisappear { model.holdsEdits = false }
        .dialog(isPresented: Binding { model.pendingLeave != nil } set: { if !$0 { model.pendingLeave = nil } }) {
            AlertCard(title: model.strings(.discardTitle)) { EmptyView() } actions: {
                Button(model.strings(.keepEditing)) { model.pendingLeave = nil }.accessibilityIdentifier("dialogCancel")
                Button(model.strings(.discard)) {
                    let leave = model.pendingLeave
                    model.pendingLeave = nil
                    model.holdsEdits = false
                    leave?()
                }
                .buttonStyle(.action(.textDestructive))
                .accessibilityIdentifier("dialogConfirm")
            }
        }
    }

    private func load() {
        guard draft == nil else { return }
        let item = model.snapshot.items.first { $0.id == request.itemId }
        draft = item.map { ItemDraft($0) } ?? ItemDraft(type: request.type, folderId: request.folderId)
        original = draft
    }

    private func save() {
        guard let draft, draft.isValid, !saving else { return }
        saving = true
        let content = draft.content
        let folderId = draft.folderId
        let id = request.itemId
        Task {
            let saved = await model.perform { session in
                if let id { return try await session.updateItem(id, content: content, folderId: folderId)?.id }
                return try await session.createItem(content, folderId: folderId).id
            }
            saving = false
            if let saved, let saved { model.finishEditing(saved) }
        }
    }
}

private struct ItemForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var scans = false
    @Binding var draft: ItemDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            field(.fieldTitle, $draft.title, "title", capitalization: .sentences)
            fields
            customFields
        }
        .dialog(isPresented: $scans) {
            ScanDialog(isPresented: $scans, placeholder: .authenticatorSecret, unrecognised: .authenticatorSecretInvalid, accept: accept)
        }
    }

    @ViewBuilder private var fields: some View {
        switch draft.type {
        case .login: loginFields
        case .card: cardFields
        case .note:
            field(.fieldNotes, $draft.note.body, "notes", kind: .multiline(6), capitalization: .sentences)
        case .identity:
            ForEach(IdentityField.allCases, id: \.self) { identity in
                field(
                    identity.label, $draft.identity[dynamicMember: identity.path], identity.rawValue,
                    keyboard: identity.keyboard, capitalization: identity == .email ? .never : .words
                )
            }
            notes($draft.identity.notes)
        case .sshKey:
            field(.sshPrivateKey, $draft.sshKey.privateKey, "privateKey", kind: .multiline(3))
            field(.sshPublicKey, $draft.sshKey.publicKey, "publicKey", kind: .multiline(3))
            field(.sshFingerprint, $draft.sshKey.fingerprint, "fingerprint")
            notes($draft.sshKey.notes)
        case .authenticator:
            field(.authenticatorIssuer, $draft.authenticator.secret.issuer, "issuer", capitalization: .words)
            field(.fieldUsername, $draft.authenticator.secret.account, "account", keyboard: .emailAddress)
            totpField(hint: .authenticatorSecretHint)
            notes($draft.authenticator.notes)
        }
    }

    @ViewBuilder private var loginFields: some View {
        field(.fieldUsername, $draft.login.username, "username", keyboard: .emailAddress)
        HStack(alignment: .bottom, spacing: 8) {
            field(.fieldPassword, $draft.login.password, "password", kind: .secret)
            PlainIconButton(icon: .autoAwesome, label: model.strings(.regenerate), identifier: "openGenerator") {
                if let generated = try? PasswordGenerator().password(PasswordRecipe()) { draft.login.password = generated }
            }
            .padding(.bottom, 4)
        }
        if !draft.login.password.isEmpty { StrengthBar(password: draft.login.password).padding(.top, 4) }
        totpField(hint: nil)
        Text(model.strings(.uriMatchTitle))
            .typography(.labelLarge)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .padding(.top, 8)
        ForEach(draft.uris) { row in
            UriEditor(uri: binding(row)) { draft.uris.removeAll { $0.id == row.id } }
        }
        AddButton(title: model.strings(.uriAdd), identifier: "addUri") { draft.uris.append(UriRow(uri: MatchableUri(uri: ""))) }
        notes($draft.login.notes)
    }

    @ViewBuilder private var cardFields: some View {
        field(.fieldCardholder, $draft.card.cardholderName, "cardholder", capitalization: .words)
        field(.fieldCardNumber, $draft.card.number, "cardNumber", keyboard: .numberPad)
        field(.cardBrand, $draft.card.brand, "brand", capitalization: .words)
        HStack(spacing: 12) {
            MenuField(title: model.strings(.cardMonth), selection: $draft.card.expiryMonth, values: Array(1...12), identifier: "cardMonth")
            MenuField(title: model.strings(.cardYear), selection: $draft.card.expiryYear, values: draft.years, identifier: "cardYear")
        }
        field(.fieldSecurityCode, $draft.card.securityCode, "securityCode", kind: .secret)
        notes($draft.card.notes)
    }

    @ViewBuilder private func totpField(hint: TextKey?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            OutlinedField(
                title: model.strings(.authenticatorSecret), text: $draft.totpText, identifier: "totpSecret", kind: .secret,
                isInvalid: !draft.isTotpValid,
                support: draft.isTotpValid ? hint.map { model.strings($0) } : model.strings(.authenticatorSecretInvalid)
            )
            PlainIconButton(icon: .qrCodeScanner, label: model.strings(.scanQr), identifier: "scanSecret") { scans = true }
                .padding(.top, 12)
        }
    }

    @ViewBuilder private var customFields: some View {
        ForEach($draft.customFields) { $row in
            CustomFieldEditor(field: $row.field) { draft.customFields.removeAll { $0.id == row.id } }
        }
        AddButton(title: model.strings(.customFieldAdd), identifier: "addCustomField") { draft.customFields.append(CustomFieldRow()) }
    }

    private func notes(_ text: Binding<String>) -> some View {
        field(.fieldNotes, text, "notes", kind: .multiline(3), capitalization: .sentences)
    }

    private func field(
        _ title: TextKey, _ text: Binding<String>, _ identifier: String, kind: OutlinedField.Kind = .plain,
        keyboard: UIKeyboardType = .default, capitalization: TextInputAutocapitalization = .never
    ) -> some View {
        OutlinedField(
            title: model.strings(title), text: text, identifier: identifier, kind: kind, keyboard: keyboard, capitalization: capitalization
        )
    }

    private func binding(_ row: UriRow) -> Binding<MatchableUri> {
        Binding {
            draft.uris.first { $0.id == row.id }?.uri ?? row.uri
        } set: { value in
            if let index = draft.uris.firstIndex(where: { $0.id == row.id }) { draft.uris[index].uri = value }
        }
    }

    private func accept(_ codes: [String]) -> Bool {
        var candidate = draft
        guard codes.count == 1 else { return false }
        candidate.totpText = codes[0]
        guard candidate.isTotpValid else { return false }
        draft.totpText = codes[0]
        if draft.type == .authenticator, draft.title.isBlank, case .authenticator(let code) = draft.content {
            draft.title = code.secret.issuer.isBlankOr(code.secret.account)
        }
        return true
    }
}

private struct AddButton: View {
    let title: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Icon(.add, size: 18)
                Text(title)
            }
        }
        .buttonStyle(.action(.text))
        .accessibilityIdentifier(identifier)
    }
}

private struct MenuField: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    @Binding var selection: Int?
    let values: [Int]
    let identifier: String

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                Text(verbatim: "—").tag(Int?.none)
                ForEach(values, id: \.self) { Text(verbatim: String($0)).tag(Int?.some($0)) }
            }
        } label: {
            OutlinedField(title: title, text: .constant(selection.map(String.init) ?? ""), identifier: identifier + ".value")
                .overlay(alignment: .trailing) {
                    Icon(.arrowDropDown).foregroundStyle(palette.onSurfaceVariant.color).padding(.trailing, 12).padding(.top, 8)
                }
                .allowsHitTesting(false)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(title)
        .accessibilityValue(selection.map(String.init) ?? "")
        .accessibilityIdentifier(identifier)
    }
}

private struct CustomFieldEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var field: CustomField
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                OutlinedField(
                    title: model.strings(.customFieldName), text: $field.name, identifier: "customName", capitalization: .sentences
                )
                PlainIconButton(icon: .close, label: named(.customFieldRemove), identifier: "removeCustomField", action: remove)
                    .padding(.top, 8)
            }
            OutlinedField(
                title: model.strings(.customFieldValue), text: $field.value, identifier: "customValue",
                kind: field.concealed ? .secret : .multiline(1)
            )
            SwitchLine(title: model.strings(.customFieldConceal), isOn: $field.concealed)
        }
    }

    private func named(_ title: TextKey) -> String { model.strings(title) + (field.name.isBlank ? "" : ", " + field.name) }
}

private struct UriEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var uri: MatchableUri
    let remove: () -> Void

    var body: some View {
        let isInvalid = uri.match == .regex && !uri.uri.isBlank && !ItemSearch.isValidRegex(uri.uri)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                OutlinedField(
                    title: model.strings(.fieldWebsite), text: $uri.uri, identifier: "website", keyboard: .URL, isInvalid: isInvalid,
                    support: isInvalid ? model.strings(.uriMatchRegexInvalid) : nil
                )
                PlainIconButton(icon: .close, label: model.strings(.uriRemove), identifier: "removeUri", action: remove).padding(.top, 12)
            }
            Menu {
                Picker(model.strings(.uriMatchTitle), selection: $uri.match) {
                    ForEach(UriMatch.allCases, id: \.self) { Text(model.strings($0.label)).tag($0) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(model.strings(uri.match.label))
                    Icon(.arrowDropDown, size: 20)
                }
            }
            .buttonStyle(.action(.text))
            .accessibilityLabel(model.strings(.uriMatchTitle))
            .accessibilityValue(model.strings(uri.match.label))
            .accessibilityIdentifier("uriMatch")
        }
    }
}

extension UriMatch {
    var label: TextKey {
        switch self {
        case .domain: .uriMatchDomain
        case .host: .uriMatchHost
        case .startsWith: .uriMatchStartsWith
        case .exact: .uriMatchExact
        case .regex: .uriMatchRegex
        case .never: .uriMatchNever
        }
    }
}
