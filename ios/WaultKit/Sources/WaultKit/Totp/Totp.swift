import CryptoKit
import Foundation
import StadeCrypto

public struct TotpCode: Equatable, Sendable {
    public let code: String
    public let secondsRemaining: Int
    public let periodSeconds: Int
}

public enum Totp {
    public static func generate(_ secret: TotpSecret, nowMillis: Int64) -> TotpCode? {
        let period = Int64(max(secret.periodSeconds, 1))
        let seconds = nowMillis / 1000
        guard let code = hotp(secret, counter: seconds / period) else { return nil }
        return TotpCode(code: code, secondsRemaining: Int(period - seconds % period), periodSeconds: Int(period))
    }

    static func hotp(_ secret: TotpSecret, counter: Int64) -> String? {
        guard var key = Base32.decode(secret.secret), !key.isEmpty else { return nil }
        defer { key.erase() }
        let message = withUnsafeBytes(of: counter.bigEndian) { Data($0) }
        let digest = authenticate(message, key: SymmetricKey(data: key), algorithm: secret.algorithm)
        let offset = Int(digest[digest.count - 1] & 0x0f)
        let binary = UInt32(digest[offset] & 0x7f) << 24
            | UInt32(digest[offset + 1]) << 16
            | UInt32(digest[offset + 2]) << 8
            | UInt32(digest[offset + 3])
        let digits = min(max(secret.digits, 6), 8)
        let modulus: UInt32 = [6: 1_000_000, 7: 10_000_000, 8: 100_000_000][digits]!
        let code = String(binary % modulus)
        return String(repeating: "0", count: digits - code.count) + code
    }

    private static func authenticate(_ message: Data, key: SymmetricKey, algorithm: TotpAlgorithm) -> [UInt8] {
        switch algorithm {
        case .sha1: Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
    }
}

public enum OtpAuthUri {
    public static func parse(_ uri: String) -> TotpSecret? {
        guard uri.lowercased().hasPrefix("otpauth://totp/") else { return nil }
        let body = String(uri.dropFirst("otpauth://".count))
        let label = percentDecode(KotlinText.before("?", in: KotlinText.after("/", in: body)))
        var parameters = [String: String]()
        for pair in KotlinText.after("?", in: body, missing: "").split(separator: "&") {
            let name = KotlinText.before("=", in: String(pair), missing: "")
            if !name.isEmpty { parameters[name.lowercased()] = percentDecode(KotlinText.after("=", in: String(pair), missing: "")) }
        }
        guard let secret = parameters["secret"], !secret.isBlank else { return nil }
        let labelIssuer = KotlinText.trimmed(KotlinText.before(":", in: label, missing: ""))
        return TotpSecret(
            secret: normalized(secret),
            issuer: (parameters["issuer"] ?? "").isBlankOr(labelIssuer),
            account: KotlinText.trimmed(KotlinText.after(":", in: label)),
            digits: parameters["digits"].flatMap(Int32.init).map { min(max(Int($0), 6), 8) } ?? 6,
            periodSeconds: parameters["period"].flatMap(Int32.init).map { max(Int($0), 1) } ?? 30,
            algorithm: TotpAlgorithm(named: parameters["algorithm"])
        )
    }

    static func normalized(_ secret: String) -> String {
        secret.uppercased().filter { $0 != " " && $0 != "-" }
    }

    static func percentDecode(_ text: String) -> String {
        let bytes = Array(text.utf8)
        var output = [UInt8]()
        var index = 0
        while index < bytes.count {
            if bytes[index] == 0x25, index + 2 < bytes.count,
               let value = UInt8(String(decoding: bytes[(index + 1)...(index + 2)], as: UTF8.self), radix: 16) {
                output.append(value)
                index += 3
            } else {
                output.append(bytes[index] == 0x2b ? 0x20 : bytes[index])
                index += 1
            }
        }
        return String(decoding: output, as: UTF8.self)
    }
}

extension TotpAlgorithm {
    init(named name: String?) {
        self = name.flatMap { TotpAlgorithm(rawValue: $0.uppercased()) } ?? .sha1
    }
}
