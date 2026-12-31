import StadeUI
import SwiftUI
import WaultKit

struct ScreenHeader: View {
    let title: String
    var onBack: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let onBack { CircleBackButton(action: onBack).padding(.top, 12).padding(.bottom, 20) } else { Color.clear.frame(height: 24) }
            Text(title)
                .typography(.headlineLarge)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("screenTitle")
                .padding(.leading, 12)
                .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TitleRow<Actions: View>: View {
    let title: String
    var onBack: (() -> Void)?
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 8) {
            if let onBack { CircleBackButton(action: onBack) }
            Text(title)
                .typography(.headlineSmall)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("screenTitle")
            actions
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct TopBar<Actions: View>: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.strings) private var strings
    let title: String
    let onBack: () -> Void
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 0) {
            PlainIconButton(icon: .arrowBack, label: strings(.back), identifier: "back", action: onBack)
            Text(title)
                .typography(.titleLarge)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("screenTitle")
            actions.buttonStyle(.action(.text))
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 64)
        .background(palette.surface.color, ignoresSafeAreaEdges: .top)
    }
}
