import Foundation

public enum ItemSearch {
    private static let regexLimit = 512
    private static let regexTargetLimit = 4096

    public static func filter(_ items: [VaultItem], query: String) -> [VaultItem] {
        let needle = KotlinText.trimmed(query).lowercased()
        guard !needle.isEmpty else { return items }
        return items
            .compactMap { item in score(item, needle).map { (item: item, score: $0, title: item.title.lowercased()) } }
            .sorted { $0.score != $1.score ? $0.score > $1.score : KotlinText.precedes($0.title, $1.title) }
            .map(\.item)
    }

    public static func matching(_ items: [VaultItem], target: String) -> [VaultItem] {
        guard !target.isBlank else { return [] }
        let targetHost = host(of: target)
        let targetDomain = targetHost.map(registrableDomain)
        return items.filter { item in
            guard case .login(let login) = item.content else { return false }
            return login.uris.contains { matches($0, target, targetHost, targetDomain) }
        }
    }

    public static func isValidRegex(_ pattern: String) -> Bool {
        !pattern.isBlank && pattern.utf16.count <= regexLimit && expression(pattern) != nil
    }

    static func host(of uri: String) -> String? {
        let body = uri.range(of: "://").map { String(uri[$0.upperBound...]) } ?? uri
        let authority = KotlinText.after("@", in: KotlinText.before("?", in: KotlinText.before("/", in: body)))
        let host = KotlinText.trimmed(KotlinText.before(":", in: authority)).lowercased()
        return host.contains(".") || host == "localhost" ? host : nil
    }

    static func registrableDomain(_ host: String) -> String {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 2 else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        return multipartSuffixes.contains(lastTwo) ? labels.suffix(3).joined(separator: ".") : lastTwo
    }

    private static func score(_ item: VaultItem, _ needle: String) -> Int? {
        func found(_ text: String) -> Bool { text.lowercased().contains(needle) }
        let title = item.title.lowercased()
        if title == needle { return 100 }
        if title.hasPrefix(needle) { return 80 }
        if title.contains(needle) { return 60 }
        switch item.content {
        case .login(let content):
            if found(content.username) { return 50 }
            if content.uris.contains(where: { found($0.uri) }) { return 40 }
        case .identity(let content):
            if found(content.email) { return 50 }
            if found("\(content.firstName) \(content.lastName)") { return 45 }
        case .card(let content):
            if found(content.cardholderName) { return 45 }
            if found(content.brand) { return 35 }
        case .note, .authenticator, .sshKey:
            break
        }
        if found(item.content.notes) { return 20 }
        return item.content.customFields.contains { found($0.name) } ? 15 : nil
    }

    private static func matches(_ candidate: MatchableUri, _ target: String, _ targetHost: String?, _ targetDomain: String?) -> Bool {
        guard !candidate.uri.isBlank else { return false }
        let candidateHost = host(of: candidate.uri)
        switch candidate.match {
        case .never: return false
        case .exact: return candidate.uri.caseInsensitiveCompare(target) == .orderedSame
        case .startsWith: return target.range(of: candidate.uri, options: [.caseInsensitive, .anchored]) != nil
        case .regex:
            guard candidate.uri.utf16.count <= regexLimit, target.utf16.count <= regexTargetLimit else { return false }
            let range = NSRange(target.startIndex..., in: target)
            return expression(candidate.uri)?.firstMatch(in: target, range: range) != nil
        case .host: return candidateHost != nil && candidateHost == targetHost
        case .domain: return candidateHost != nil && candidateHost.map(registrableDomain) == targetDomain
        }
    }

    private static func expression(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    private static let multipartSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "net.uk",
        "com.tr", "org.tr", "net.tr", "gov.tr", "edu.tr", "k12.tr",
        "com.au", "net.au", "org.au", "edu.au", "gov.au",
        "com.br", "com.cn", "com.mx", "com.ar", "com.sg", "com.hk",
        "co.jp", "or.jp", "ne.jp", "ac.jp", "go.jp",
        "co.kr", "or.kr", "ne.kr", "go.kr",
        "co.in", "net.in", "org.in", "gov.in",
        "co.za", "org.za", "co.nz", "net.nz", "org.nz"
    ]
}
