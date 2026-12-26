import Foundation

public enum PasswordExportFormat: String, Sendable {
    case bitwarden = "Bitwarden"
    case onePassword = "1Password"
    case chrome = "Chrome"
    case lastPass = "LastPass"
    case keePass = "KeePass"
}

public struct ImportedRecord: Equatable, Sendable {
    public let content: ItemContent
    public let folderName: String?
    public let favorite: Bool
}

public struct VaultImportPreview: Equatable, Sendable {
    public let format: PasswordExportFormat
    public let records: [ImportedRecord]
    public let skipped: Int

    public var folderNames: [String] {
        Set(records.compactMap(\.folderName)).sorted(by: KotlinText.precedes)
    }
}

public enum VaultImport {
    public static func preview(_ text: String) -> VaultImportPreview? {
        let rows = Csv.parse(text)
        guard rows.count >= 2 else { return nil }
        let header = rows[0].map { KotlinText.trimmed($0).lowercased() }
        guard let format = format(of: header) else { return nil }
        let columns = Dictionary(header.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let converted = rows.dropFirst().map { row in
            record(format, Row(columns: columns, cells: row))
        }
        let records = converted.compactMap { $0 }
        guard !records.isEmpty else { return nil }
        return VaultImportPreview(format: format, records: records, skipped: converted.count - records.count)
    }

    private struct Row {
        let columns: [String: Int]
        let cells: [String]

        subscript(_ name: String) -> String {
            guard let index = columns[name], cells.indices.contains(index) else { return "" }
            return KotlinText.trimmed(cells[index])
        }
    }

    private static func format(of header: [String]) -> PasswordExportFormat? {
        let columns = Set(header)
        if header.contains(where: { $0.hasPrefix("login_") || $0.hasPrefix("card_") || $0.hasPrefix("identity_") }) { return .bitwarden }
        if columns.isSuperset(of: ["type", "folder", "favorite"]) { return .bitwarden }
        if columns.isSuperset(of: ["grouping", "url", "username", "password"]) { return .lastPass }
        let titled = columns.isSuperset(of: ["title", "username", "password"])
        if titled, !columns.isDisjoint(with: ["urls", "websites", "vault"]) { return .onePassword }
        if columns.isSuperset(of: ["name", "url", "username", "password"]) { return .chrome }
        return titled ? .keePass : nil
    }

    private static func record(_ format: PasswordExportFormat, _ row: Row) -> ImportedRecord? {
        switch format {
        case .bitwarden: bitwarden(row)
        case .onePassword: onePassword(row)
        case .chrome: login(row, title: "name", folder: nil, notes: "note")
        case .lastPass: login(row, title: "name", folder: "grouping", notes: "extra")
        case .keePass: login(row, title: "title", folder: "group", notes: "notes")
        }
    }

    private static func bitwarden(_ row: Row) -> ImportedRecord? {
        let title = row["name"], notes = row["notes"]
        guard !title.isBlank else { return nil }
        let content: ItemContent
        switch row["type"].lowercased() {
        case "card":
            var card = CardContent(title: title)
            card.cardholderName = row["card_cardholdername"]
            card.number = row["card_number"]
            card.brand = row["card_brand"]
            card.expiryMonth = Int32(row["card_expmonth"]).map(Int.init)
            card.expiryYear = Int32(row["card_expyear"]).map(Int.init)
            card.securityCode = row["card_code"]
            card.notes = notes
            card.customFields = customFields(row["fields"])
            content = .card(card)
        case "note", "securenote":
            var note = NoteContent(title: title)
            note.body = notes
            note.customFields = customFields(row["fields"])
            content = .note(note)
        case "identity":
            var identity = IdentityContent(title: title)
            identity.firstName = row["identity_firstname"]
            identity.lastName = row["identity_lastname"]
            identity.email = row["identity_email"]
            identity.phone = row["identity_phone"]
            identity.addressLine1 = row["identity_address1"]
            identity.addressLine2 = row["identity_address2"]
            identity.city = row["identity_city"]
            identity.postalCode = row["identity_postalcode"]
            identity.country = row["identity_country"]
            identity.notes = notes
            identity.customFields = customFields(row["fields"])
            content = .identity(identity)
        default:
            var login = LoginContent(title: title)
            login.username = row["login_username"]
            login.password = row["login_password"]
            login.totp = totp(row["login_totp"])
            login.uris = uris(row["login_uri"])
            login.notes = notes
            login.customFields = customFields(row["fields"])
            content = .login(login)
        }
        let favorite = row["favorite"]
        return ImportedRecord(
            content: content, folderName: row["folder"].nonBlank, favorite: favorite == "1" || favorite.lowercased() == "true"
        )
    }

    private static func onePassword(_ row: Row) -> ImportedRecord? {
        guard let title = row["title"].nonBlank else { return nil }
        var login = LoginContent(title: title)
        login.username = row["username"]
        login.password = row["password"]
        login.totp = totp(row["otpauth"].nonBlank ?? row["one-time password"])
        login.uris = uris(row["urls"].nonBlank ?? row["websites"])
        login.notes = row["notes"]
        return ImportedRecord(content: .login(login), folderName: row["vault"].nonBlank, favorite: row["favorite"].lowercased() == "true")
    }

    private static func login(_ row: Row, title: String, folder: String?, notes: String) -> ImportedRecord? {
        guard let title = row[title].nonBlank ?? row["url"].nonBlank else { return nil }
        var login = LoginContent(title: title)
        login.username = row["username"]
        login.password = row["password"]
        login.uris = uris(row["url"])
        login.totp = totp(row["totp"])
        login.notes = row[notes]
        return ImportedRecord(content: .login(login), folderName: folder.flatMap { row[$0].nonBlank }, favorite: false)
    }

    private static func uris(_ text: String) -> [MatchableUri] {
        text.components(separatedBy: CharacterSet(charactersIn: ",\n;"))
            .map(KotlinText.trimmed)
            .filter { !$0.isEmpty && $0 != "http://" && $0 != "https://" }
            .map { MatchableUri(uri: $0) }
    }

    private static func customFields(_ text: String) -> [CustomField] {
        text.components(separatedBy: "\n").filter { !$0.isBlank }.map { line in
            guard let separator = line.range(of: ": ") else { return CustomField(name: KotlinText.trimmed(line), value: "") }
            return CustomField(
                name: KotlinText.trimmed(String(line[..<separator.lowerBound])),
                value: KotlinText.trimmed(String(line[separator.upperBound...]))
            )
        }
    }

    private static func totp(_ text: String) -> TotpSecret? {
        if text.isEmpty { return nil }
        if let parsed = OtpAuthUri.parse(text) { return parsed }
        let units = text.uppercased().utf16.filter { KotlinText.isLetter($0) || KotlinText.isDigit($0) }
        return units.count < 16 ? nil : TotpSecret(secret: String(decoding: units, as: UTF16.self))
    }
}

private extension String {
    var nonBlank: String? { isBlank ? nil : self }
}
