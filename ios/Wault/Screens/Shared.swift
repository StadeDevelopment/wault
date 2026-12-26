import StadeUI
import SwiftUI
import WaultKit

struct Screen<Content: View>: View {
    @Environment(\.stadePalette) private var palette
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) { content }
                .frame(maxWidth: 640)
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(palette.background.color)
    }
}

struct Chevron: View {
    @Environment(\.stadePalette) private var palette

    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(palette.onSurfaceVariant.color)
            .accessibilityHidden(true)
    }
}

struct RowButton<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var systemImage: String?
    var tint: Color?
    var position = GroupPosition.single
    var destructive = false
    var identifier: String?
    let action: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        Button(action: action) {
            StadeRow(
                title: title, subtitle: subtitle, systemImage: systemImage, imageTint: tint,
                position: position, destructive: destructive, trailing: trailing
            )
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier(identifier ?? title)
    }
}

struct FieldText: View {
    let title: String
    @Binding var text: String
    var identifier: String
    var keyboard = UIKeyboardType.default
    var capitalization = TextInputAutocapitalization.never
    var multiline = false
    var isInvalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !text.isEmpty {
                Text(title).font(StadeFont.label).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            TextField(title, text: $text, axis: multiline ? .vertical : .horizontal)
                .lineLimit(multiline ? 3...12 : 1...1)
                .keyboardType(keyboard)
                .textInputAutocapitalization(capitalization)
                .autocorrectionDisabled()
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
        }
        .padding(.vertical, 8)
        .modifier(StadeFieldBackground(isInvalid: isInvalid))
    }
}

struct ErrorText: View {
    @Environment(\.stadePalette) private var palette
    let text: String

    var body: some View {
        Text(text)
            .font(StadeFont.bodySmall)
            .foregroundStyle(palette.error.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("error")
    }
}

extension StrengthLevel {
    var tint: Color {
        switch self {
        case .critical: StadeSignal.critical
        case .weak: StadeSignal.weak
        case .fair: StadeSignal.fair
        case .strong: StadeSignal.strong
        case .excellent: StadeSignal.excellent
        }
    }

    var label: TextKey {
        switch self {
        case .critical: .strengthCritical
        case .weak: .strengthWeak
        case .fair: .strengthFair
        case .strong: .strengthStrong
        case .excellent: .strengthExcellent
        }
    }
}

extension ItemType {
    var symbol: String {
        switch self {
        case .login: "key.fill"
        case .card: "creditcard.fill"
        case .note: "note.text"
        case .identity: "person.text.rectangle.fill"
        case .sshKey: "terminal.fill"
        case .authenticator: "shield.lefthalf.filled"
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

    var systemImage: String {
        switch self {
        case .folder: "folder.fill"
        case .bank: "building.columns.fill"
        case .work: "briefcase.fill"
        case .home: "house.fill"
        case .shopping: "cart.fill"
        case .gaming: "gamecontroller.fill"
        case .school: "graduationcap.fill"
        case .family: "figure.2.and.child.holdinghands"
        case .cloud: "cloud.fill"
        case .personal: "heart.fill"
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
}
