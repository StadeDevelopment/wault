import Foundation

public enum HealthIssue: String, CaseIterable, Sendable {
    case reused = "Reused"
    case weak = "Weak"
    case old = "Old"
    case missingTotp = "MissingTotp"
    case expiringCard = "ExpiringCard"

    fileprivate var weight: Double {
        switch self {
        case .reused: 3
        case .weak: 4
        case .old, .missingTotp: 1
        case .expiringCard: 0.5
        }
    }
}

public struct HealthFinding: Equatable, Hashable, Sendable {
    public let issue: HealthIssue
    public let itemId: String
    public let title: String
    public let detail: String
}

public struct ReuseGroup: Equatable, Identifiable, Sendable {
    public struct Member: Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
    }

    public let members: [Member]
    public var id: String { members.map(\.id).sorted().joined(separator: "|") }
}

public struct HealthReport: Equatable, Sendable {
    public let score: Int
    public let totalLogins: Int
    public let findings: [HealthFinding]
    public let reuseGroups: [ReuseGroup]

    public func findings(_ issue: HealthIssue) -> [HealthFinding] {
        findings.filter { $0.issue == issue }
    }
}

public enum VaultHealth {
    private static let millisPerDay: Int64 = 86_400_000
    private static let oldPasswordDays: Int64 = 365

    public static func analyze(_ items: [VaultItem], nowMillis: Int64) -> HealthReport {
        let logins = items.compactMap { item -> (item: VaultItem, login: LoginContent)? in
            guard case .login(let login) = item.content else { return nil }
            return (item, login)
        }
        let withPassword = logins.filter { !$0.login.password.isBlank }
        var findings = [HealthFinding]()
        var groups = [ReuseGroup]()

        let sharing = Dictionary(grouping: withPassword.map(\.item)) { item -> String in
            guard case .login(let login) = item.content else { return "" }
            return login.password
        }
        var handled = Set<String>()
        for (_, login) in withPassword where handled.insert(login.password).inserted {
            guard let peers = sharing[login.password], peers.count > 1 else { continue }
            groups.append(ReuseGroup(members: peers.map { .init(id: $0.id, title: $0.displayTitle) }))
            for item in peers {
                let others = peers.map(\.displayTitle).filter { $0 != item.title }
                findings.append(finding(.reused, item, others.joined(separator: ", ")))
            }
        }

        for (item, login) in withPassword {
            let strength = StrengthMeter.evaluate(login.password)
            if strength.level <= .weak { findings.append(finding(.weak, item, "\(Int(strength.entropyBits)) bits")) }
            let age = (nowMillis - (login.passwordChangedAt ?? item.createdAt)) / millisPerDay
            if age > oldPasswordDays { findings.append(finding(.old, item, "\(age)")) }
            if login.totp == nil, login.uris.contains(where: { ItemSearch.host(of: $0.uri).map(totpHosts.contains) ?? false }) {
                findings.append(finding(.missingTotp, item, ""))
            }
        }

        for item in items {
            guard case .card(let card) = item.content, let month = card.expiryMonth, let year = card.expiryYear,
                  expiresSoon(year: year, month: month, nowMillis: nowMillis)
            else { continue }
            findings.append(finding(.expiringCard, item, "\(month)/\(year)"))
        }

        return HealthReport(
            score: score(logins.count, findings),
            totalLogins: logins.count,
            findings: findings,
            reuseGroups: groups.enumerated()
                .sorted { ($1.element.members.count, $0.offset) < ($0.element.members.count, $1.offset) }
                .map(\.element)
        )
    }

    private static func finding(_ issue: HealthIssue, _ item: VaultItem, _ detail: String) -> HealthFinding {
        HealthFinding(issue: issue, itemId: item.id, title: item.title, detail: detail)
    }

    private static func score(_ logins: Int, _ findings: [HealthFinding]) -> Int {
        guard logins > 0 else { return 100 }
        let weighted = findings.reduce(0) { $0 + $1.issue.weight }
        return Int(min(max(100 * (1 - weighted / (Double(logins) * 8)), 0), 100))
    }

    private static func expiresSoon(year: Int, month: Int, nowMillis: Int64) -> Bool {
        let days = Int(nowMillis / millisPerDay)
        let currentYear = 1970 + days / 365
        let currentMonth = min(max(days % 365 / 30 + 1, 1), 12)
        return (year - currentYear) * 12 + month - currentMonth <= 3
    }

    private static let totpHosts: Set<String> = [
        "github.com", "gitlab.com", "google.com", "accounts.google.com",
        "amazon.com", "paypal.com", "dropbox.com", "microsoft.com",
        "live.com", "cloudflare.com", "digitalocean.com", "aws.amazon.com"
    ]
}
