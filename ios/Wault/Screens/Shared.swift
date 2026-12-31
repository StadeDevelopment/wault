import StadeUI
import SwiftUI
import WaultKit

struct Page<Content: View>: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.homeBarClearance) private var clearance
    var inset: CGFloat = 16
    var width: CGFloat = 640
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: width)
                .padding(.horizontal, inset)
                .padding(.bottom, clearance + 24)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
    }
}

extension EnvironmentValues {
    @Entry var homeBarClearance: CGFloat = 0
}

struct RowGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View { VStack(spacing: 2) { content } }
}

extension ItemType {
    var icon: WaultIcon {
        switch self {
        case .login: .key
        case .card: .creditCard
        case .note: .notes
        case .identity: .badge
        case .sshKey: .terminal
        case .authenticator: .shield
        }
    }

    var label: TextKey {
        switch self {
        case .login: .newLogin
        case .card: .newCard
        case .note: .newNote
        case .identity: .newIdentity
        case .sshKey: .newSshKey
        case .authenticator: .newAuthenticator
        }
    }
}

extension VaultItem {
    var subtitle: String? {
        let text = switch content {
        case .login(let login): login.username
        case .card(let card): card.brand
        case .identity(let identity): identity.email
        case .sshKey(let key): key.fingerprint
        case .authenticator(let code): code.secret.issuer
        case .note: ""
        }
        return text.isBlank ? nil : text
    }
}

enum FolderSymbol: String, CaseIterable {
    case folder, bank, work, home, shopping, gaming, school, family, cloud, personal

    init(id: String) { self = FolderSymbol(rawValue: id) ?? .folder }

    var icon: WaultIcon {
        switch self {
        case .folder: .folder
        case .bank: .accountBalance
        case .work: .work
        case .home: .home
        case .shopping: .shoppingCart
        case .gaming: .sportsEsports
        case .school: .school
        case .family: .familyRestroom
        case .cloud: .cloud
        case .personal: .favorite
        }
    }

    var label: TextKey {
        switch self {
        case .folder: .iconFolder
        case .bank: .iconBank
        case .work: .iconWork
        case .home: .iconHome
        case .shopping: .iconShopping
        case .gaming: .iconGaming
        case .school: .iconSchool
        case .family: .iconFamily
        case .cloud: .iconCloud
        case .personal: .iconPersonal
        }
    }
}

extension Localizer {
    func remaining(_ seconds: Int) -> String {
        switch seconds {
        case ..<60: self(.remainingSeconds, seconds)
        case ..<3600: self(.remainingMinutes, (seconds + 59) / 60)
        default: self(.remainingHours, (seconds + 3599) / 3600)
        }
    }

    func elapsed(since millis: Int64, now: Date) -> String {
        let seconds = Int(now.timeIntervalSince1970) - Int(millis / 1000)
        return switch seconds {
        case ..<60: self(.justNow)
        case ..<3600: plural(.minutesAgo, seconds / 60)
        case ..<86400: plural(.hoursAgo, seconds / 3600)
        default: plural(.daysAgo, seconds / 86400)
        }
    }
}

extension String {
    func chunked(_ size: Int) -> String {
        stride(from: 0, to: count, by: size).map { String(dropFirst($0).prefix(size)) }.joined(separator: " ")
    }

    var spelled: String { map(String.init).joined(separator: " ") }
}
