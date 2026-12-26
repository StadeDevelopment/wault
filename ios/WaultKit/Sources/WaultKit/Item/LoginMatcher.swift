import Foundation

public enum LoginMatcher {
    public static func isFillable(_ item: VaultItem) -> Bool {
        guard case .login(let login) = item.content else { return false }
        return !login.password.isEmpty
    }

    public static func matches(_ items: [VaultItem], services: [String]) -> [VaultItem] {
        let logins = items.filter(isFillable)
        var seen = Set<String>()
        return services.compactMap(address).flatMap { ItemSearch.matching(logins, target: $0) }.filter { seen.insert($0.id).inserted }
    }

    public static func displayName(_ service: String) -> String {
        address(service).flatMap { URLComponents(string: $0)?.host } ?? service
    }

    private static func address(_ service: String) -> String? {
        let text = KotlinText.trimmed(service).lowercased()
        guard !text.isEmpty else { return nil }
        return text.contains("://") ? KotlinText.trimmed(service) : "https://" + text
    }
}
