import SwiftUI

enum WaultIcon: String {
    case accountBalance = "AccountBalance"
    case add = "Add"
    case arrowBack = "ArrowBack"
    case arrowDropDown = "ArrowDropDown"
    case arrowForward = "ArrowForward"
    case autoAwesome = "AutoAwesome"
    case autoAwesomeOutlined = "AutoAwesomeOutlined"
    case badge = "Badge"
    case check = "Check"
    case close = "Close"
    case cloud = "Cloud"
    case contentCopy = "ContentCopy"
    case contentPaste = "ContentPaste"
    case createNewFolder = "CreateNewFolder"
    case creditCard = "CreditCard"
    case darkMode = "DarkMode"
    case deleteForever = "DeleteForever"
    case devices = "Devices"
    case edit = "Edit"
    case expandMore = "ExpandMore"
    case familyRestroom = "FamilyRestroom"
    case favorite = "Favorite"
    case fingerprint = "Fingerprint"
    case folder = "Folder"
    case healthAndSafety = "HealthAndSafety"
    case healthAndSafetyOutlined = "HealthAndSafetyOutlined"
    case home = "Home"
    case info = "Info"
    case key = "Key"
    case keyboard = "Keyboard"
    case keyboardArrowRight = "KeyboardArrowRight"
    case language = "Language"
    case layers = "Layers"
    case lock = "Lock"
    case lockOutlined = "LockOutlined"
    case notes = "Notes"
    case palette = "Palette"
    case qrCodeScanner = "QrCodeScanner"
    case refresh = "Refresh"
    case schedule = "Schedule"
    case school = "School"
    case search = "Search"
    case security = "Security"
    case settings = "Settings"
    case settingsOutlined = "SettingsOutlined"
    case shield = "Shield"
    case shieldOutlined = "ShieldOutlined"
    case shoppingCart = "ShoppingCart"
    case sportsEsports = "SportsEsports"
    case star = "Star"
    case starBorder = "StarBorder"
    case storage = "Storage"
    case sync = "Sync"
    case terminal = "Terminal"
    case upload = "Upload"
    case visibility = "Visibility"
    case visibilityOff = "VisibilityOff"
    case warning = "Warning"
    case wifi = "Wifi"
    case work = "Work"
}

struct Icon: View {
    private let icon: WaultIcon
    private let size: CGFloat

    init(_ icon: WaultIcon, size: CGFloat = 24) {
        self.icon = icon
        self.size = size
    }

    var body: some View {
        Image("Icon" + icon.rawValue)
            .resizable()
            .renderingMode(.template)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
