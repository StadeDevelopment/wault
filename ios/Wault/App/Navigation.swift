import WaultKit

enum HomeTab: Int, CaseIterable {
    case vault
    case authenticator
    case generator
    case health
    case settings

    var title: TextKey {
        switch self {
        case .vault: .tabVault
        case .authenticator: .tabAuthenticator
        case .generator: .tabGenerator
        case .health: .tabHealth
        case .settings: .tabSettings
        }
    }

    var identifier: String { "tab.\(self)" }

    func icon(selected: Bool) -> WaultIcon {
        switch self {
        case .vault: selected ? .lock : .lockOutlined
        case .authenticator: selected ? .shield : .shieldOutlined
        case .generator: selected ? .autoAwesome : .autoAwesomeOutlined
        case .health: selected ? .healthAndSafety : .healthAndSafetyOutlined
        case .settings: selected ? .settings : .settingsOutlined
        }
    }
}

enum SettingsSection: Hashable {
    case appearance
    case security
    case autofill
    case sync
    case data
    case language
    case about
    case licenses
}

enum VaultFilter: Hashable {
    case favorites
    case folder(String)
}

struct EditorRequest: Hashable {
    var itemId: String?
    var type = ItemType.login
    var folderId: String?
}

enum Route: Hashable {
    case item(String)
    case edit(EditorRequest)
    case settings(SettingsSection)
    case devices
    case pair(joining: Bool)
}
