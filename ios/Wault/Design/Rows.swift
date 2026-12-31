import StadeUI
import SwiftUI
import WaultKit

struct RowContent<Trailing: View>: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    var subtitle: String?
    var icon: WaultIcon?
    var symbol: String?
    var tint: Color?
    var destructive = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 16) {
            if icon != nil || symbol != nil {
                Group {
                    if let symbol { Image(systemName: symbol).font(.system(size: 20, weight: .medium)) } else if let icon { Icon(icon, size: 22) }
                }
                .foregroundStyle(tint ?? titleTone)
                .frame(width: 44, height: 44)
                .background(palette.surfaceContainerHighest.color, in: Circle())
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).typography(.titleMedium).foregroundStyle(titleTone)
                if let subtitle {
                    Text(subtitle)
                        .typography(.bodySmall)
                        .foregroundStyle(palette.onSurfaceVariant.color.opacity(isEnabled ? 1 : 0.38))
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 72)
    }

    private var titleTone: Color {
        if !isEnabled { return palette.onBackground.color.opacity(0.38) }
        return destructive ? palette.error.color : palette.onBackground.color
    }
}

extension GroupPosition {
    func outline(pressed: Bool) -> UnevenRoundedRectangle {
        let top: CGFloat = pressed ? 36 : self == .single || self == .top ? 20 : 6
        let bottom: CGFloat = pressed ? 36 : self == .single || self == .bottom ? 20 : 6
        return UnevenRoundedRectangle(
            topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top
        )
    }
}

struct RowPressStyle: ButtonStyle {
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var position = GroupPosition.single

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        configuration.label
            .background(palette.surfaceContainer.color, in: position.outline(pressed: isPressed && !reduceMotion))
            .contentShape(position.outline(pressed: false))
            .scaleEffect(isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(isPressed && reduceMotion ? 0.7 : 1)
            .animation(.spring(duration: 0.35, bounce: 0.5), value: isPressed)
    }
}

struct Row<Trailing: View>: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    var subtitle: String?
    var icon: WaultIcon?
    var symbol: String?
    var tint: Color?
    var position = GroupPosition.single
    @ViewBuilder var trailing: Trailing

    var body: some View {
        RowContent(title: title, subtitle: subtitle, icon: icon, symbol: symbol, tint: tint) { trailing }
            .background(palette.surfaceContainer.color, in: position.outline(pressed: false))
            .accessibilityElement(children: .combine)
    }
}

extension Row where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, icon: WaultIcon? = nil, symbol: String? = nil, position: GroupPosition = .single) {
        self.init(title: title, subtitle: subtitle, icon: icon, symbol: symbol, position: position) { EmptyView() }
    }
}

struct RowButton<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var icon: WaultIcon?
    var tint: Color?
    var position = GroupPosition.single
    var destructive = false
    var identifier: String?
    let action: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        Button(action: action) {
            RowContent(title: title, subtitle: subtitle, icon: icon, tint: tint, destructive: destructive, trailing: trailing)
        }
        .buttonStyle(RowPressStyle(position: position))
        .accessibilityIdentifier(identifier ?? title)
    }
}

extension RowButton where Trailing == EmptyView {
    init(
        title: String, subtitle: String? = nil, icon: WaultIcon? = nil, tint: Color? = nil, position: GroupPosition = .single,
        destructive: Bool = false, identifier: String? = nil, action: @escaping () -> Void
    ) {
        self.init(
            title: title, subtitle: subtitle, icon: icon, tint: tint, position: position,
            destructive: destructive, identifier: identifier, action: action
        ) { EmptyView() }
    }
}

struct Chevron: View {
    @Environment(\.stadePalette) private var palette

    var body: some View { Icon(.keyboardArrowRight, size: 22).foregroundStyle(palette.onSurfaceVariant.color) }
}

struct SelectedCheck: View {
    @Environment(\.stadePalette) private var palette

    var body: some View { Icon(.check, size: 22).foregroundStyle(palette.primary.color) }
}

struct SwitchTrack: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    let isOn: Bool

    var body: some View {
        Capsule()
            .fill(isOn ? palette.primary.color : palette.surfaceContainerHighest.color)
            .overlay { if !isOn { Capsule().strokeBorder(palette.outline.color, lineWidth: 2) } }
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(isOn ? palette.onPrimary.color : palette.outline.color)
                    .frame(width: isOn ? 24 : 16, height: isOn ? 24 : 16)
                    .padding(.horizontal, isOn ? 4 : 8)
            }
            .frame(width: 52, height: 32)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct SwitchRow: View {
    let title: String
    var subtitle: String?
    var icon: WaultIcon?
    var symbol: String?
    @Binding var isOn: Bool
    var position = GroupPosition.single
    var identifier: String?

    var body: some View {
        Button { withAnimation(.easeOut(duration: 0.18)) { isOn.toggle() } } label: {
            RowContent(title: title, subtitle: subtitle, icon: icon, symbol: symbol) { SwitchTrack(isOn: isOn) }
        }
        .buttonStyle(RowPressStyle(position: position))
        .accessibilityRepresentation {
            Toggle(isOn: $isOn) {
                Text(title)
                if let subtitle { Text(subtitle) }
            }
            .accessibilityIdentifier(identifier ?? title)
        }
    }
}

struct SwitchLine: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { withAnimation(.easeOut(duration: 0.18)) { isOn.toggle() } } label: {
            HStack(spacing: 16) {
                Text(title).typography(.bodyMedium).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                SwitchTrack(isOn: isOn)
            }
            .frame(minHeight: 48)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(title, isOn: $isOn).accessibilityIdentifier(title) }
    }
}

struct SectionLabel: View {
    @Environment(\.stadePalette) private var palette
    let text: String
    var top: CGFloat = 20

    init(_ text: String, top: CGFloat = 20) {
        self.text = text
        self.top = top
    }

    var body: some View {
        Text(text)
            .typography(.labelMedium)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12)
            .padding(.top, top)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

struct FootNote: View {
    @Environment(\.stadePalette) private var palette
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .typography(.bodySmall)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 16)
    }
}

struct EmptyMessage: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    var message = ""

    var body: some View {
        VStack(spacing: 8) {
            Text(title).typography(.titleMedium)
            if !message.isEmpty { Text(message).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color) }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(32)
    }
}

struct ErrorText: View {
    @Environment(\.stadePalette) private var palette
    let text: String

    var body: some View {
        Text(text)
            .typography(.bodySmall)
            .foregroundStyle(palette.error.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("error")
    }
}
