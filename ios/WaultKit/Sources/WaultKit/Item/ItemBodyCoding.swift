import Foundation

extension CustomField: Decodable {
    private enum Keys: String, CodingKey { case name, value, concealed }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        name = try values.decode(String.self, forKey: .name)
        value = try values.decode(String.self, forKey: .value)
        concealed = try values.value(.concealed, default: false)
    }

    var json: OrderedJSON {
        .object([("name", .string(name)), ("value", .string(value)), ("concealed", .boolean(concealed))])
    }
}

extension PasswordHistoryEntry {
    var json: OrderedJSON {
        .object([("password", .string(password)), ("replacedAt", .integer(replacedAt))])
    }
}

extension TotpSecret: Decodable {
    private enum Keys: String, CodingKey { case secret, issuer, account, digits, periodSeconds, algorithm }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        secret = try values.decode(String.self, forKey: .secret)
        issuer = try values.value(.issuer, default: "")
        account = try values.value(.account, default: "")
        digits = try values.number(.digits, default: 6)
        periodSeconds = try values.number(.periodSeconds, default: 30)
        algorithm = try values.value(.algorithm, default: .sha1)
    }

    var json: OrderedJSON {
        .object([
            ("secret", .string(secret)),
            ("issuer", .string(issuer)),
            ("account", .string(account)),
            ("digits", .number(digits)),
            ("periodSeconds", .number(periodSeconds)),
            ("algorithm", .string(algorithm.rawValue))
        ])
    }
}

extension MatchableUri: Decodable {
    private enum Keys: String, CodingKey { case uri, match }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        uri = try values.decode(String.self, forKey: .uri)
        match = try values.value(.match, default: .domain)
    }

    var json: OrderedJSON {
        .object([("uri", .string(uri)), ("match", .string(match.rawValue))])
    }
}

extension ItemContent: Decodable {
    private enum Keys: String, CodingKey {
        case kind, title, username, password, totp, uris, passwordHistory, passwordChangedAt, notes, customFields
        case cardholderName, number, brand, expiryMonth, expiryYear, securityCode, body
        case firstName, lastName, email, phone, addressLine1, addressLine2, city, postalCode, country, nationalId, passportNumber
        case secret, privateKey, publicKey, fingerprint
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        let title = try values.decode(String.self, forKey: .title)
        let customFields: [CustomField] = try values.value(.customFields, default: [])
        func text(_ key: Keys) throws -> String { try values.value(key, default: "") }

        switch try values.decode(ItemType.self, forKey: .kind) {
        case .login:
            var content = LoginContent(title: title)
            content.username = try text(.username)
            content.password = try text(.password)
            content.totp = try values.decodeIfPresent(TotpSecret.self, forKey: .totp)
            content.uris = try values.value(.uris, default: [])
            content.passwordHistory = try values.value(.passwordHistory, default: [])
            content.passwordChangedAt = try values.decodeIfPresent(Int64.self, forKey: .passwordChangedAt)
            content.notes = try text(.notes)
            content.customFields = customFields
            self = .login(content)
        case .card:
            var content = CardContent(title: title)
            content.cardholderName = try text(.cardholderName)
            content.number = try text(.number)
            content.brand = try text(.brand)
            content.expiryMonth = try values.optionalNumber(.expiryMonth)
            content.expiryYear = try values.optionalNumber(.expiryYear)
            content.securityCode = try text(.securityCode)
            content.notes = try text(.notes)
            content.customFields = customFields
            self = .card(content)
        case .note:
            var content = NoteContent(title: title)
            content.body = try text(.body)
            content.customFields = customFields
            self = .note(content)
        case .identity:
            var content = IdentityContent(title: title)
            content.firstName = try text(.firstName)
            content.lastName = try text(.lastName)
            content.email = try text(.email)
            content.phone = try text(.phone)
            content.addressLine1 = try text(.addressLine1)
            content.addressLine2 = try text(.addressLine2)
            content.city = try text(.city)
            content.postalCode = try text(.postalCode)
            content.country = try text(.country)
            content.nationalId = try text(.nationalId)
            content.passportNumber = try text(.passportNumber)
            content.notes = try text(.notes)
            content.customFields = customFields
            self = .identity(content)
        case .authenticator:
            var content = AuthenticatorContent(title: title, secret: try values.decode(TotpSecret.self, forKey: .secret))
            content.notes = try text(.notes)
            content.customFields = customFields
            self = .authenticator(content)
        case .sshKey:
            var content = SshKeyContent(title: title)
            content.privateKey = try text(.privateKey)
            content.publicKey = try text(.publicKey)
            content.fingerprint = try text(.fingerprint)
            content.notes = try text(.notes)
            content.customFields = customFields
            self = .sshKey(content)
        }
    }

    var json: OrderedJSON {
        var members: [(String, OrderedJSON)] = [("kind", .string(type.rawValue)), ("title", .string(title))]
        switch self {
        case .login(let content):
            members += [
                ("username", .string(content.username)),
                ("password", .string(content.password)),
                ("totp", content.totp?.json ?? .null),
                ("uris", .array(content.uris.map(\.json))),
                ("passwordHistory", .array(content.passwordHistory.map(\.json))),
                ("passwordChangedAt", .optional(content.passwordChangedAt)),
                ("notes", .string(content.notes))
            ]
        case .card(let content):
            members += [
                ("cardholderName", .string(content.cardholderName)),
                ("number", .string(content.number)),
                ("brand", .string(content.brand)),
                ("expiryMonth", .optional(content.expiryMonth)),
                ("expiryYear", .optional(content.expiryYear)),
                ("securityCode", .string(content.securityCode)),
                ("notes", .string(content.notes))
            ]
        case .note(let content):
            members.append(("body", .string(content.body)))
        case .identity(let content):
            members += [
                ("firstName", .string(content.firstName)),
                ("lastName", .string(content.lastName)),
                ("email", .string(content.email)),
                ("phone", .string(content.phone)),
                ("addressLine1", .string(content.addressLine1)),
                ("addressLine2", .string(content.addressLine2)),
                ("city", .string(content.city)),
                ("postalCode", .string(content.postalCode)),
                ("country", .string(content.country)),
                ("nationalId", .string(content.nationalId)),
                ("passportNumber", .string(content.passportNumber)),
                ("notes", .string(content.notes))
            ]
        case .authenticator(let content):
            members += [("secret", content.secret.json), ("notes", .string(content.notes))]
        case .sshKey(let content):
            members += [
                ("privateKey", .string(content.privateKey)),
                ("publicKey", .string(content.publicKey)),
                ("fingerprint", .string(content.fingerprint)),
                ("notes", .string(content.notes))
            ]
        }
        members.append(("customFields", .array(customFields.map(\.json))))
        return .object(members)
    }
}

extension ItemBody: Decodable {
    private enum Keys: String, CodingKey { case content, folderId, favorite }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        content = try values.decode(ItemContent.self, forKey: .content)
        folderId = try values.decodeIfPresent(String.self, forKey: .folderId)
        favorite = try values.value(.favorite, default: false)
    }

    var json: OrderedJSON {
        .object([("content", content.json), ("folderId", .optional(folderId)), ("favorite", .boolean(favorite))])
    }
}
