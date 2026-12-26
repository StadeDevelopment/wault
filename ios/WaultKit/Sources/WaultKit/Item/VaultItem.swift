import Foundation

public enum ItemType: String, CaseIterable, Codable, Sendable {
    case login
    case card
    case note
    case identity
    case sshKey
    case authenticator
}

public enum TotpAlgorithm: String, CaseIterable, Codable, Sendable {
    case sha1 = "SHA1"
    case sha256 = "SHA256"
    case sha512 = "SHA512"
}

public enum UriMatch: String, CaseIterable, Codable, Sendable {
    case domain
    case host
    case startsWith
    case exact
    case regex
    case never
}

public struct CustomField: Equatable, Hashable, Sendable {
    public var name: String
    public var value: String
    public var concealed: Bool

    public init(name: String, value: String, concealed: Bool = false) {
        self.name = name
        self.value = value
        self.concealed = concealed
    }
}

public struct PasswordHistoryEntry: Equatable, Hashable, Decodable, Sendable {
    public var password: String
    public var replacedAt: Int64

    public init(password: String, replacedAt: Int64) {
        self.password = password
        self.replacedAt = replacedAt
    }
}

public struct TotpSecret: Equatable, Hashable, Sendable {
    public var secret: String
    public var issuer: String
    public var account: String
    public var digits: Int
    public var periodSeconds: Int
    public var algorithm: TotpAlgorithm

    public init(
        secret: String,
        issuer: String = "",
        account: String = "",
        digits: Int = 6,
        periodSeconds: Int = 30,
        algorithm: TotpAlgorithm = .sha1
    ) {
        self.secret = secret
        self.issuer = issuer
        self.account = account
        self.digits = digits
        self.periodSeconds = periodSeconds
        self.algorithm = algorithm
    }
}

public struct MatchableUri: Equatable, Hashable, Sendable {
    public var uri: String
    public var match: UriMatch

    public init(uri: String, match: UriMatch = .domain) {
        self.uri = uri
        self.match = match
    }
}

public struct LoginContent: Equatable, Hashable, Sendable {
    public var title: String
    public var username = ""
    public var password = ""
    public var totp: TotpSecret?
    public var uris: [MatchableUri] = []
    public var passwordHistory: [PasswordHistoryEntry] = []
    public var passwordChangedAt: Int64?
    public var notes = ""
    public var customFields: [CustomField] = []

    public init(title: String) { self.title = title }
}

public struct CardContent: Equatable, Hashable, Sendable {
    public var title: String
    public var cardholderName = ""
    public var number = ""
    public var brand = ""
    public var expiryMonth: Int?
    public var expiryYear: Int?
    public var securityCode = ""
    public var notes = ""
    public var customFields: [CustomField] = []

    public init(title: String) { self.title = title }
}

public struct NoteContent: Equatable, Hashable, Sendable {
    public var title: String
    public var body = ""
    public var customFields: [CustomField] = []

    public init(title: String) { self.title = title }
}

public struct IdentityContent: Equatable, Hashable, Sendable {
    public var title: String
    public var firstName = ""
    public var lastName = ""
    public var email = ""
    public var phone = ""
    public var addressLine1 = ""
    public var addressLine2 = ""
    public var city = ""
    public var postalCode = ""
    public var country = ""
    public var nationalId = ""
    public var passportNumber = ""
    public var notes = ""
    public var customFields: [CustomField] = []

    public init(title: String) { self.title = title }
}

public struct AuthenticatorContent: Equatable, Hashable, Sendable {
    public var title: String
    public var secret: TotpSecret
    public var notes = ""
    public var customFields: [CustomField] = []

    public init(title: String, secret: TotpSecret) {
        self.title = title
        self.secret = secret
    }
}

public struct SshKeyContent: Equatable, Hashable, Sendable {
    public var title: String
    public var privateKey = ""
    public var publicKey = ""
    public var fingerprint = ""
    public var notes = ""
    public var customFields: [CustomField] = []

    public init(title: String) { self.title = title }
}

public enum ItemContent: Equatable, Hashable, Sendable {
    case login(LoginContent)
    case card(CardContent)
    case note(NoteContent)
    case identity(IdentityContent)
    case authenticator(AuthenticatorContent)
    case sshKey(SshKeyContent)

    public var type: ItemType {
        switch self {
        case .login: .login
        case .card: .card
        case .note: .note
        case .identity: .identity
        case .authenticator: .authenticator
        case .sshKey: .sshKey
        }
    }

    public var title: String {
        switch self {
        case .login(let content): content.title
        case .card(let content): content.title
        case .note(let content): content.title
        case .identity(let content): content.title
        case .authenticator(let content): content.title
        case .sshKey(let content): content.title
        }
    }

    public var notes: String {
        switch self {
        case .login(let content): content.notes
        case .card(let content): content.notes
        case .note(let content): content.body
        case .identity(let content): content.notes
        case .authenticator(let content): content.notes
        case .sshKey(let content): content.notes
        }
    }

    public var customFields: [CustomField] {
        switch self {
        case .login(let content): content.customFields
        case .card(let content): content.customFields
        case .note(let content): content.customFields
        case .identity(let content): content.customFields
        case .authenticator(let content): content.customFields
        case .sshKey(let content): content.customFields
        }
    }
}

public struct ItemBody: Equatable, Sendable {
    public var content: ItemContent
    public var folderId: String?
    public var favorite: Bool

    public init(content: ItemContent, folderId: String? = nil, favorite: Bool = false) {
        self.content = content
        self.folderId = folderId
        self.favorite = favorite
    }
}

public struct VaultItem: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public var content: ItemContent
    public var folderId: String?
    public var favorite: Bool
    public var createdAt: Int64
    public var updatedAt: Int64
    public var revision: Int64
    public var updatedBy: String
    public var deleted: Bool

    public init(
        id: String,
        content: ItemContent,
        folderId: String? = nil,
        favorite: Bool = false,
        createdAt: Int64,
        updatedAt: Int64,
        revision: Int64,
        updatedBy: String,
        deleted: Bool = false
    ) {
        self.id = id
        self.content = content
        self.folderId = folderId
        self.favorite = favorite
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.revision = revision
        self.updatedBy = updatedBy
        self.deleted = deleted
    }

    public var type: ItemType { content.type }
    public var title: String { content.title }
    public var displayTitle: String { title.isBlankOr(String(id.prefix(8))) }
}

public struct Folder: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var icon: String
    public var createdAt: Int64
    public var updatedAt: Int64
    public var revision: Int64
    public var updatedBy: String
}
