import StadeUI
import SwiftUI
import WaultKit

extension StadePalette {
    var primaryContainer: TonePair { TonePair(0xe2e2e2, 0x2c2c2c) }
    var onPrimaryContainer: TonePair { TonePair(0x000000, 0xf2f2f2) }
    var surface: TonePair { TonePair(0xffffff, 0x121212) }
    var outlineVariant: TonePair { TonePair(0xdadada, 0x2e2e2e) }
}

enum TypeStyle {
    case headlineLarge
    case headlineSmall
    case titleLarge
    case titleMedium
    case titleSmall
    case bodyLarge
    case bodyMedium
    case bodySmall
    case labelLarge
    case labelMedium
    case labelSmall

    var size: CGFloat {
        switch self {
        case .headlineLarge: 34
        case .headlineSmall: 24
        case .titleLarge: 22
        case .titleMedium: 17
        case .bodyLarge: 16
        case .titleSmall, .bodyMedium, .labelLarge: 14
        case .bodySmall: 13
        case .labelMedium: 12
        case .labelSmall: 11
        }
    }

    var weight: Font.Weight {
        switch self {
        case .headlineLarge, .bodyLarge, .bodyMedium, .bodySmall: .regular
        case .headlineSmall, .labelLarge, .labelMedium, .labelSmall: .medium
        case .titleLarge, .titleMedium, .titleSmall: .semibold
        }
    }

    var tracking: CGFloat {
        switch self {
        case .headlineLarge: -0.6
        case .headlineSmall: -0.3
        case .titleLarge: -0.2
        case .labelLarge: 0.1
        case .labelMedium, .labelSmall: 0.4
        default: 0
        }
    }

    var textStyle: UIFont.TextStyle {
        switch self {
        case .headlineLarge: .largeTitle
        case .headlineSmall: .title1
        case .titleLarge: .title2
        case .titleMedium: .headline
        case .bodyLarge: .callout
        case .titleSmall, .bodyMedium, .labelLarge: .subheadline
        case .bodySmall: .footnote
        case .labelMedium: .caption1
        case .labelSmall: .caption2
        }
    }

    func size(at typeSize: DynamicTypeSize) -> CGFloat {
        size * Self.systemSize(textStyle, UIContentSizeCategory(typeSize)) / Self.systemSize(textStyle, .large)
    }

    private static func systemSize(_ style: UIFont.TextStyle, _ category: UIContentSizeCategory) -> CGFloat {
        UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: category)).pointSize
    }
}

private struct Typography: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    let style: TypeStyle
    let design: Font.Design

    func body(content: Content) -> some View {
        content.font(.system(size: style.size(at: typeSize), weight: style.weight, design: design)).tracking(design == .monospaced ? 0 : style.tracking)
    }
}

extension View {
    func typography(_ style: TypeStyle, design: Font.Design = .default) -> some View {
        modifier(Typography(style: style, design: design))
    }
}

private struct StringsKey: EnvironmentKey {
    static let defaultValue = WaultResources.localizer(.preferred())
}

extension EnvironmentValues {
    var strings: Localizer {
        get { self[StringsKey.self] }
        set { self[StringsKey.self] = newValue }
    }
}
