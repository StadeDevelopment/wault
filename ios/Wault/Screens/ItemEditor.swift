import StadeUI
import SwiftUI
import WaultKit

struct ItemEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ItemDraft
    @State private var confirmsDiscard = false
    @State private var showsGenerator = false
    @State private var saving = false
    @State private var scans = false
    private let original: ItemDraft
    private let item: VaultItem?

    init(request: EditorRequest) {
        let draft = request.item.map { ItemDraft($0) } ?? ItemDraft(type: request.type, folderId: request.folderId)
        original = draft
        item = request.item
        _draft = State(initialValue: draft)
    }

    var body: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: 10) {
                    FieldText(
                        title: model.strings(draft.type == .authenticator ? .authenticatorIssuer : .fieldTitle),
                        text: $draft.title, identifier: "title", capitalization: .sentences
                    )
                    fields
                    customFields
                    folderPicker
                }
                .padding(.top, 12)
            }
            .navigationTitle(model.strings(item == nil ? draft.type.label : .edit))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.strings(.cancel)) { if draft == original { dismiss() } else { confirmsDiscard = true } }
                        .accessibilityIdentifier("cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.strings(.save), action: save)
                        .disabled(!draft.isValid || saving)
                        .accessibilityIdentifier("save")
                }
            }
            .alert(model.strings(.discardTitle), isPresented: $confirmsDiscard) {
                Button(model.strings(.discard), role: .destructive) { dismiss() }
                Button(model.strings(.keepEditing), role: .cancel) {}
            }
            .sheet(isPresented: $scans) {
                ScanSheet(
                    title: .scanQr, instruction: .scanInstruction, placeholder: .authenticatorSecret,
                    unrecognised: .authenticatorSecretInvalid
                ) { codes in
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
            .sheet(isPresented: $showsGenerator) {
                GeneratorSheet { draft.login.password = $0 }
            }
        }
        .interactiveDismissDisabled(draft != original)
    }

    @ViewBuilder private var fields: some View {
        switch draft.type {
        case .login: loginFields
        case .card: cardFields
        case .note:
            FieldText(title: model.strings(.fieldNotes), text: $draft.note.body, identifier: "notes", capitalization: .sentences, multiline: true)
        case .identity:
            ForEach(IdentityField.allCases, id: \.self) { field in
                FieldText(
                    title: model.strings(field.label), text: $draft.identity[dynamicMember: field.path],
                    identifier: field.rawValue, keyboard: field.keyboard, capitalization: field == .email ? .never : .words
                )
            }
            notes($draft.identity.notes)
        case .sshKey:
            FieldText(title: model.strings(.sshPrivateKey), text: $draft.sshKey.privateKey, identifier: "privateKey", multiline: true)
            FieldText(title: model.strings(.sshPublicKey), text: $draft.sshKey.publicKey, identifier: "publicKey", multiline: true)
            FieldText(title: model.strings(.sshFingerprint), text: $draft.sshKey.fingerprint, identifier: "fingerprint")
            notes($draft.sshKey.notes)
        case .authenticator:
            FieldText(title: model.strings(.fieldUsername), text: $draft.authenticator.secret.account, identifier: "account", keyboard: .emailAddress)
            totpField(hint: .authenticatorSecretHint)
            notes($draft.authenticator.notes)
        }
    }

    @ViewBuilder private var loginFields: some View {
        FieldText(title: model.strings(.fieldUsername), text: $draft.login.username, identifier: "username", keyboard: .emailAddress)
        StadeSecretField(text: $draft.login.password, labels: model.secretLabels(.fieldPassword), identifier: "password")
        if !draft.login.password.isEmpty {
            StrengthView(entropyBits: StrengthMeter.evaluate(draft.login.password).entropyBits).padding(.horizontal, 12)
        }
        Button { showsGenerator = true } label: { Label(model.strings(.tabGenerator), systemImage: "wand.and.stars") }
            .buttonStyle(StadeFilledButtonStyle(.tonal))
            .accessibilityIdentifier("openGenerator")
        ForEach(draft.uris) { row in
            UriEditor(uri: binding(row), remove: { draft.uris.removeAll { $0.id == row.id } })
        }
        Button { draft.uris.append(UriRow(uri: MatchableUri(uri: ""))) } label: {
            Label(model.strings(.uriAdd), systemImage: "plus")
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("addUri")
        totpField(hint: nil)
        notes($draft.login.notes)
    }

    @ViewBuilder private var cardFields: some View {
        FieldText(title: model.strings(.fieldCardholder), text: $draft.card.cardholderName, identifier: "cardholder", capitalization: .words)
        FieldText(title: model.strings(.fieldCardNumber), text: $draft.card.number, identifier: "cardNumber", keyboard: .numberPad)
        FieldText(title: model.strings(.cardBrand), text: $draft.card.brand, identifier: "brand", capitalization: .words)
        HStack {
            picker(.cardMonth, $draft.card.expiryMonth, Array(1...12))
            picker(.cardYear, $draft.card.expiryYear, draft.years)
        }
        StadeSecretField(text: $draft.card.securityCode, labels: model.secretLabels(.fieldSecurityCode), identifier: "securityCode")
        notes($draft.card.notes)
    }

    private func picker(_ title: TextKey, _ selection: Binding<Int?>, _ values: [Int]) -> some View {
        HStack {
            Text(model.strings(title)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Picker(model.strings(title), selection: selection) {
                Text("—").tag(Int?.none)
                ForEach(values, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
            }
            .labelsHidden()
        }
        .modifier(StadeFieldBackground())
    }

    @ViewBuilder private func totpField(hint: TextKey?) -> some View {
        StadeSecretField(
            text: $draft.totpText, labels: model.secretLabels(.authenticatorSecret),
            identifier: "totpSecret", isInvalid: !draft.isTotpValid
        )
        Button { scans = true } label: { Label(model.strings(.scanQr), systemImage: "qrcode.viewfinder") }
            .frame(minHeight: 44)
            .accessibilityIdentifier("scanSecret")
        if !draft.isTotpValid {
            ErrorText(text: model.strings(.authenticatorSecretInvalid))
        } else if let hint {
            Text(model.strings(hint)).font(StadeFont.bodySmall).foregroundStyle(.secondary).padding(.horizontal, 12)
        }
    }

    @ViewBuilder private var customFields: some View {
        ForEach($draft.customFields) { $row in
            CustomFieldEditor(field: $row.field) { draft.customFields.removeAll { $0.id == row.id } }
        }
        Button { draft.customFields.append(CustomFieldRow()) } label: {
            Label(model.strings(.customFieldAdd), systemImage: "plus")
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("addCustomField")
    }

    private func notes(_ text: Binding<String>) -> some View {
        FieldText(title: model.strings(.fieldNotes), text: text, identifier: "notes", capitalization: .sentences, multiline: true)
    }

    private var folderPicker: some View {
        HStack {
            Text(model.strings(.fieldFolder)).foregroundStyle(.secondary)
            Spacer()
            Picker(model.strings(.fieldFolder), selection: $draft.folderId) {
                Text(model.strings(.noFolder)).tag(String?.none)
                ForEach(model.snapshot.folders) { Text($0.name).tag(String?.some($0.id)) }
            }
            .labelsHidden()
        }
        .modifier(StadeFieldBackground())
    }

    private func binding(_ row: UriRow) -> Binding<MatchableUri> {
        Binding {
            draft.uris.first { $0.id == row.id }?.uri ?? row.uri
        } set: { value in
            if let index = draft.uris.firstIndex(where: { $0.id == row.id }) { draft.uris[index].uri = value }
        }
    }

    private func save() {
        guard draft.isValid, !saving else { return }
        saving = true
        let content = draft.content
        let folderId = draft.folderId
        let id = item?.id
        Task {
            let saved = await model.perform { session in
                if let id { return try await session.updateItem(id, content: content, folderId: folderId) != nil }
                try await session.createItem(content, folderId: folderId)
                return true
            }
            saving = false
            if saved == true { dismiss() }
        }
    }
}

private struct CustomFieldEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var field: CustomField
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(spacing: 2) {
                FieldText(title: model.strings(.customFieldName), text: $field.name, identifier: "customName", capitalization: .sentences)
                if field.concealed {
                    StadeSecretField(text: $field.value, labels: model.secretLabels(.customFieldValue), identifier: "customValue")
                } else {
                    FieldText(title: model.strings(.customFieldValue), text: $field.value, identifier: "customValue", multiline: true)
                }
            }
            Menu {
                Toggle(isOn: $field.concealed) { Label(model.strings(.customFieldConceal), systemImage: "eye.slash") }
                Button(model.strings(.customFieldRemove), systemImage: "trash", role: .destructive, action: remove)
            } label: {
                Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(model.strings(.customFieldOptions) + (field.name.isBlank ? "" : ", " + field.name))
            .accessibilityIdentifier("customOptions")
        }
    }
}

private struct UriEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var uri: MatchableUri
    let remove: () -> Void

    var body: some View {
        let invalid = uri.match == .regex && !uri.uri.isBlank && !ItemSearch.isValidRegex(uri.uri)
        HStack {
            FieldText(title: model.strings(.fieldWebsite), text: $uri.uri, identifier: "website", keyboard: .URL, isInvalid: invalid)
            Menu {
                Picker(model.strings(.uriMatchTitle), selection: $uri.match) {
                    ForEach(UriMatch.allCases, id: \.self) { Text(model.strings($0.label)).tag($0) }
                }
                Button(model.strings(.uriRemove), systemImage: "trash", role: .destructive, action: remove)
            } label: {
                Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(model.strings(.uriMatchTitle))
        }
        if invalid { ErrorText(text: model.strings(.uriMatchRegexInvalid)) }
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
