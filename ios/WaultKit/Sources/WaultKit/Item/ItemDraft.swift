import Foundation

public struct UriRow: Equatable, Identifiable, Sendable {
    public let id = UUID()
    public var uri: MatchableUri

    public init(uri: MatchableUri) { self.uri = uri }
}

public struct CustomFieldRow: Equatable, Identifiable, Sendable {
    public let id = UUID()
    public var field: CustomField
    let existed: Bool

    public init() {
        field = CustomField(name: "", value: "")
        existed = false
    }

    init(_ field: CustomField) {
        self.field = field
        existed = true
    }

    var isKept: Bool { existed || !field.name.isBlank || !field.value.isBlank }
}

public struct ItemDraft: Equatable, Sendable {
    public let type: ItemType
    public var title = ""
    public var folderId: String?
    public var login = LoginContent(title: "")
    public var card = CardContent(title: "")
    public var note = NoteContent(title: "")
    public var identity = IdentityContent(title: "")
    public var sshKey = SshKeyContent(title: "")
    public var authenticator = AuthenticatorContent(title: "", secret: TotpSecret(secret: ""))
    public var uris: [UriRow] = []
    public var totpText = ""
    public var customFields: [CustomFieldRow] = []

    public init(type: ItemType, folderId: String? = nil) {
        self.type = type
        self.folderId = folderId
        if type == .login { uris = [UriRow(uri: MatchableUri(uri: ""))] }
    }

    public init(_ item: VaultItem) {
        type = item.type
        title = item.title
        folderId = item.folderId
        customFields = item.content.customFields.map(CustomFieldRow.init)
        switch item.content {
        case .login(let content):
            login = content
            uris = content.uris.map(UriRow.init)
            totpText = content.totp?.secret ?? ""
        case .card(let content): card = content
        case .note(let content): note = content
        case .identity(let content): identity = content
        case .sshKey(let content): sshKey = content
        case .authenticator(let content):
            authenticator = content
            totpText = content.secret.secret
        }
    }

    public var isTotpValid: Bool { totpText.isBlank || totp != nil }

    public var isValid: Bool {
        guard !title.isBlank, isTotpValid else { return false }
        switch type {
        case .authenticator: return totp != nil
        case .login: return uris.allSatisfy { $0.uri.match != .regex || $0.uri.uri.isBlank || ItemSearch.isValidRegex($0.uri.uri) }
        default: return true
        }
    }

    public var years: [Int] {
        let current = Calendar(identifier: .gregorian).component(.year, from: Date())
        return Array(Set(Array(current...(current + 15)) + [card.expiryYear].compactMap { $0 })).sorted()
    }

    public var content: ItemContent {
        let customFields = customFields.filter(\.isKept).map(\.field)
        switch type {
        case .login:
            var content = login
            content.title = title
            content.customFields = customFields
            content.uris = uris.map(\.uri).filter { !$0.uri.isBlank }
            content.totp = totp
            return .login(content)
        case .card:
            var content = card
            content.title = title
            content.customFields = customFields
            return .card(content)
        case .note:
            var content = note
            content.title = title
            content.customFields = customFields
            return .note(content)
        case .identity:
            var content = identity
            content.title = title
            content.customFields = customFields
            return .identity(content)
        case .sshKey:
            var content = sshKey
            content.title = title
            content.customFields = customFields
            return .sshKey(content)
        case .authenticator:
            var content = authenticator
            content.title = title
            content.customFields = customFields
            if let totp { content.secret = totp }
            return .authenticator(content)
        }
    }

    private var totp: TotpSecret? {
        guard !totpText.isBlank else { return nil }
        if let parsed = OtpAuthUri.parse(KotlinText.trimmed(totpText)) {
            return Totp.hotp(parsed, counter: 0) == nil ? nil : parsed
        }
        var secret = type == .authenticator ? authenticator.secret : login.totp ?? TotpSecret(secret: "")
        if type == .authenticator, secret.issuer.isBlank { secret.issuer = title }
        secret.secret = OtpAuthUri.normalized(KotlinText.trimmed(totpText))
        return Totp.hotp(secret, counter: 0) == nil ? nil : secret
    }
}
