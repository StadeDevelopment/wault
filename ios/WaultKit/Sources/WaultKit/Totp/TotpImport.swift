import Foundation

public struct ImportedCode: Equatable, Sendable {
    public let secret: TotpSecret
    public let label: String

    init(_ secret: TotpSecret) {
        self.secret = secret
        label = switch (secret.issuer.isBlank, secret.account.isBlank) {
        case (false, false): "\(secret.issuer) (\(secret.account))"
        case (false, true): secret.issuer
        case (true, false): secret.account
        case (true, true): "Authenticator"
        }
    }

    public var content: ItemContent {
        .authenticator(AuthenticatorContent(title: label, secret: secret))
    }
}

public enum TotpImportFormat: String, Sendable {
    case otpAuthUri = "otpauth"
    case googleAuthenticator = "Google Authenticator"
    case aegis = "Aegis"
    case twoFas = "2FAS"
    case andOtp = "andOTP"
}

public struct TotpImportPreview: Equatable, Sendable {
    public let format: TotpImportFormat
    public let codes: [ImportedCode]
    public let skipped: Int
}

public enum TotpImport {
    public static func isEncryptedBackup(_ payload: String) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { return false }
        if root["db"] is String { return true }
        return (root["servicesEncrypted"] as? String).map { !$0.isBlank } ?? false
    }

    public static func preview(_ payload: String) -> TotpImportPreview? {
        let text = KotlinText.trimmed(payload)
        guard !text.isEmpty else { return nil }
        return migration(text) ?? links(text) ?? backup(text)
    }

    private static func links(_ text: String) -> TotpImportPreview? {
        let lines = text.split(whereSeparator: \.isNewline).map { KotlinText.trimmed(String($0)) }.filter { !$0.isEmpty }
        let secrets = lines.map(OtpAuthUri.parse)
        return preview(.otpAuthUri, secrets)
    }

    private static func migration(_ text: String) -> TotpImportPreview? {
        guard text.lowercased().hasPrefix("otpauth-migration://") else { return nil }
        let query = KotlinText.after("?", in: text, missing: "").split(separator: "&").map(String.init)
        guard let pair = query.first(where: { KotlinText.before("=", in: $0) == "data" }) else { return nil }
        var encoded = OtpAuthUri.percentDecode(KotlinText.after("=", in: pair, missing: ""))
            .filter { !$0.isNewline && $0 != "\t" }
            .replacingOccurrences(of: " ", with: "+")
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while encoded.hasSuffix("=") { encoded.removeLast() }
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let bytes = Data(base64Encoded: encoded), let secrets = MigrationPayload.secrets(in: bytes) else { return nil }
        return preview(.googleAuthenticator, secrets)
    }

    private static func backup(_ text: String) -> TotpImportPreview? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { return nil }
        let format: TotpImportFormat
        let entries: Any?
        if let database = (root as? [String: Any])?["db"] {
            format = .aegis
            entries = (database as? [String: Any])?["entries"]
        } else if let services = (root as? [String: Any])?["services"] {
            format = .twoFas
            entries = services
        } else {
            format = .andOtp
            entries = root is [Any] ? root : [root]
        }
        return preview(format, (entries as? [Any] ?? []).map { ($0 as? [String: Any]).flatMap { BackupEntry($0).secret } })
    }

    private static func preview(_ format: TotpImportFormat, _ secrets: [TotpSecret?]) -> TotpImportPreview? {
        let codes = secrets.compactMap { $0 }.map(ImportedCode.init)
        guard !codes.isEmpty else { return nil }
        return TotpImportPreview(format: format, codes: codes, skipped: secrets.count - codes.count)
    }
}

private struct BackupEntry {
    private let scopes: [[String: Any]]

    init(_ entry: [String: Any]) {
        scopes = [entry] + ["info", "otp"].compactMap { entry[$0] as? [String: Any] }
    }

    var secret: TotpSecret? {
        guard let value = text("secret"), !value.isBlank, (text("type") ?? text("tokenType") ?? "totp").lowercased() == "totp" else { return nil }
        return TotpSecret(
            secret: OtpAuthUri.normalized(value),
            issuer: text("issuer") ?? "",
            account: text("name") ?? text("account") ?? text("label") ?? "",
            digits: number("digits") ?? 6,
            periodSeconds: number("period") ?? 30,
            algorithm: TotpAlgorithm(named: text("algorithm") ?? text("algo"))
        )
    }

    private func text(_ key: String) -> String? {
        scopes.lazy.compactMap { $0[key] as? String }.first
    }

    private func number(_ key: String) -> Int? {
        scopes.lazy.compactMap { ($0[key] as? NSNumber).flatMap { Int32(exactly: $0) } }.first.map(Int.init)
    }
}

private enum MigrationPayload {
    static func secrets(in data: Data) -> [TotpSecret?]? {
        var reader = ProtobufReader(data)
        var secrets = [TotpSecret?]()
        while let field = reader.next() {
            if case .bytes(1, let entry) = field { secrets.append(secret(in: entry)) }
        }
        return secrets
    }

    private static func secret(in data: Data) -> TotpSecret? {
        var reader = ProtobufReader(data)
        var key = Data()
        var secret = TotpSecret(secret: "")
        while let field = reader.next() {
            switch field {
            case .bytes(1, let value): key = value
            case .bytes(2, let value): secret.account = String(decoding: value, as: UTF8.self)
            case .bytes(3, let value): secret.issuer = String(decoding: value, as: UTF8.self)
            case .number(4, let value): secret.algorithm = value == 2 ? .sha256 : value == 3 ? .sha512 : .sha1
            case .number(5, let value): secret.digits = value == 2 ? 8 : 6
            case .number(6, 1): return nil
            default: continue
            }
        }
        guard !key.isEmpty else { return nil }
        secret.secret = Base32.encode(key)
        return secret
    }
}

private struct ProtobufReader {
    enum Field {
        case number(UInt64, UInt64)
        case bytes(UInt64, Data)
        case ignored
    }

    private var remaining: Data

    init(_ data: Data) { remaining = data }

    mutating func next() -> Field? {
        guard let tag = varint(), tag >> 3 != 0 else { return nil }
        switch tag & 7 {
        case 0: return varint().map { .number(tag >> 3, $0) }
        case 1: return take(8).map { _ in .ignored }
        case 2: return varint().flatMap(Int.init(exactly:)).flatMap { take($0) }.map { .bytes(tag >> 3, $0) }
        case 5: return take(4).map { _ in .ignored }
        default: return nil
        }
    }

    private mutating func varint() -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while shift < 64, let byte = remaining.popFirst() {
            value |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }

    private mutating func take(_ count: Int) -> Data? {
        guard count <= remaining.count else { return nil }
        defer { remaining = remaining.dropFirst(count) }
        return Data(remaining.prefix(count))
    }
}
