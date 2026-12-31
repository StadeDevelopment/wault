import Foundation
import StadeSecurity
import StadeStorage

enum AppIdentity {
    static let biometricAccount = "master-password"

    static var version: String { value("CFBundleShortVersionString") ?? "" }

    static var keychain: KeychainNamespace {
        guard let product = value("WaultProduct"), let group = value("WaultKeychainGroup"),
              let namespace = try? KeychainNamespace(product: product, accessGroup: group)
        else { fatalError("WaultKeychainGroup does not belong to this app") }
        return namespace
    }

    fileprivate static func value(_ key: String) -> String? {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

enum VaultLocation {
    private static let folder = "Vault"

    static func shared() -> URL? {
        AppIdentity.value("WaultAppGroup")
            .flatMap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:))?
            .appendingPathComponent(folder, isDirectory: true)
    }

    static var tor: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Tor", isDirectory: true)
    }

    static func resolve() throws -> URL {
        if let shared = shared() { return try ProtectedDirectory(url: shared).url }
        return try ProtectedDirectory.applicationSupport(named: folder).url
    }
}
