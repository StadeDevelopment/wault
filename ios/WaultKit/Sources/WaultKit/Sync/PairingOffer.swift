import Foundation
import StadeCrypto

public struct PairingOffer: Equatable, Sendable {
    static let prefix = "wault://pair-v2?d="
    static let legacyPrefix = "wault://pair?d="
    static let maximumMetadata = 4096
    private static let maximumCode = 5500

    let vaultId: String
    let deviceId: String
    let label: String
    let platform: String
    let signingKey: Data
    let agreementKey: Data
    let onionAddress: String?
    let lanAddress: String?
    let nonce: Data

    var metadata: Data {
        OrderedJSON.object([
            ("v", .string(vaultId)),
            ("d", .string(deviceId)),
            ("l", .string(label)),
            ("p", .string(platform)),
            ("s", .string(signingKey.base64URL)),
            ("a", .string(agreementKey.base64URL)),
            ("o", .optional(onionAddress)),
            ("h", .optional(lanAddress)),
            ("n", .string(nonce.base64URL))
        ]).encoded
    }

    var code: String { Self.prefix + metadata.base64URL }

    static func isLegacy(_ code: String) -> Bool { KotlinText.trimmed(code).hasPrefix(legacyPrefix) }
}

extension PairingOffer {
    init?(code: String) {
        let code = KotlinText.trimmed(code)
        guard code.hasPrefix(Self.prefix), code.utf16.count <= Self.maximumCode,
              let metadata = Data(base64URL: String(code.dropFirst(Self.prefix.count)))
        else { return nil }
        self.init(metadata: metadata)
    }

    init?(metadata: Data) {
        guard (1...Self.maximumMetadata).contains(metadata.count),
              let offer = try? JSONDecoder().decode(Self.self, from: metadata),
              offer.signingKey.count == 32, offer.agreementKey.count == 32, offer.nonce.count == 32,
              (1...128).contains(offer.deviceId.utf16.count), offer.metadata == metadata
        else { return nil }
        self = offer
    }
}

extension PairingOffer: Decodable {
    private enum CodingKeys: String, CodingKey { case v, d, l, p, s, a, o, h, n }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func bytes(_ key: CodingKeys) throws -> Data {
            guard let data = Data(base64URL: try values.decode(String.self, forKey: key)) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "base64")
            }
            return data
        }
        self.init(
            vaultId: try values.decode(String.self, forKey: .v),
            deviceId: try values.decode(String.self, forKey: .d),
            label: try values.decode(String.self, forKey: .l),
            platform: try values.decode(String.self, forKey: .p),
            signingKey: try bytes(.s),
            agreementKey: try bytes(.a),
            onionAddress: try values.decodeIfPresent(String.self, forKey: .o),
            lanAddress: try values.decodeIfPresent(String.self, forKey: .h),
            nonce: try bytes(.n)
        )
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    init?(base64URL text: String) {
        guard !text.contains(where: { $0 == "+" || $0 == "/" }) else { return nil }
        self.init(base64Encoded: text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/"))
    }
}
