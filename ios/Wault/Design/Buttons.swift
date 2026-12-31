import StadeUI
import SwiftUI
import WaultKit

struct ActionButtonStyle: ButtonStyle {
    enum Kind {
        case filled
        case outlined
        case text
        case outlinedDestructive
        case textDestructive
    }

    @Environment(\.stadePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    var kind = Kind.filled
    var fills = false
    var height: CGFloat = 40

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .typography(.labelLarge)
            .multilineTextAlignment(.center)
            .padding(.horizontal, isText ? 12 : 24)
            .padding(.vertical, 6)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: height)
            .foregroundStyle(isEnabled ? content : palette.onBackground.color.opacity(0.38))
            .background(container, in: Capsule())
            .overlay { if isOutlined { Capsule().strokeBorder(outline, lineWidth: 1) } }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }

    private var isText: Bool { kind == .text || kind == .textDestructive }
    private var isOutlined: Bool { kind == .outlined || kind == .outlinedDestructive }
    private var outline: Color { isEnabled ? palette.outline.color : palette.onBackground.color.opacity(0.12) }

    private var content: Color {
        switch kind {
        case .filled: palette.onPrimary.color
        case .outlined, .text: palette.primary.color
        case .outlinedDestructive, .textDestructive: palette.error.color
        }
    }

    private var container: Color {
        guard kind == .filled else { return .clear }
        return isEnabled ? palette.primary.color : palette.onBackground.color.opacity(0.12)
    }
}

extension ButtonStyle where Self == ActionButtonStyle {
    static func action(_ kind: ActionButtonStyle.Kind = .filled, fills: Bool = false, height: CGFloat = 40) -> ActionButtonStyle {
        ActionButtonStyle(kind: kind, fills: fills, height: height)
    }
}

struct PressScaleStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var scale: CGFloat = 0.88

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
            .animation(.spring(duration: 0.35, bounce: 0.5), value: configuration.isPressed)
    }
}

struct CircleIconButton: View {
    @Environment(\.stadePalette) private var palette
    let icon: WaultIcon
    let label: String
    var identifier: String?
    var tint: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) { CircleIcon(icon: icon, tint: tint) }
            .buttonStyle(PressScaleStyle())
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier ?? label)
    }
}

struct CircleIcon: View {
    @Environment(\.stadePalette) private var palette
    let icon: WaultIcon
    var tint: Color?

    var body: some View {
        Icon(icon, size: 20)
            .foregroundStyle(tint ?? palette.onBackground.color)
            .frame(width: 44, height: 44)
            .background(palette.surfaceContainerHigh.color, in: Circle())
            .contentShape(Circle())
    }
}

struct CircleBackButton: View {
    @Environment(\.strings) private var strings
    let action: () -> Void

    var body: some View {
        CircleIconButton(icon: .arrowBack, label: strings(.back), identifier: "back", action: action)
    }
}

struct PlainIconButton: View {
    @Environment(\.stadePalette) private var palette
    let icon: WaultIcon
    let label: String
    var identifier: String?
    var size: CGFloat = 24
    let action: () -> Void

    var body: some View {
        Button(action: action) { Icon(icon, size: size).frame(width: 48, height: 48).contentShape(Rectangle()) }
            .buttonStyle(PressScaleStyle())
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier ?? label)
    }
}

struct SegmentedChoice<Value: Hashable>: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    let options: [(value: Value, title: String, identifier: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.element.value) { index, option in
                let isSelected = selection == option.value
                if index > 0 { Rectangle().fill(palette.outline.color).frame(width: 1) }
                Button { selection = option.value } label: {
                    HStack(spacing: 8) {
                        if isSelected { Icon(.check, size: 18) }
                        Text(option.title).typography(.labelLarge).lineLimit(2).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(isSelected ? palette.onSecondaryContainer.color : palette.onBackground.color)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: .infinity)
                    .background(isSelected ? palette.secondaryContainer.color : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier(option.identifier)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(typeSize.isAccessibilitySize ? AnyShape(RoundedRectangle(cornerRadius: 20)) : AnyShape(Capsule()))
        .overlay {
            if typeSize.isAccessibilitySize {
                RoundedRectangle(cornerRadius: 20).strokeBorder(palette.outline.color, lineWidth: 1)
            } else {
                Capsule().strokeBorder(palette.outline.color, lineWidth: 1)
            }
        }
        .padding(.vertical, 2)
        .animation(.easeOut(duration: 0.18), value: selection)
    }
}

struct StepSlider: View {
    private static let thumb: CGFloat = 4
    private static let gap: CGFloat = 6
    private static let track: CGFloat = 16
    private static let tick: CGFloat = 4

    @Environment(\.stadePalette) private var palette
    @GestureState private var isDragging = false
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let count = range.upperBound - range.lowerBound
            let inset = Self.track / 2
            let span = width - 2 * inset
            let center = inset + span * CGFloat(value - range.lowerBound) / CGFloat(count)
            let half = (isDragging ? Self.thumb / 2 : Self.thumb) / 2
            ZStack(alignment: .leading) {
                UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8, bottomTrailingRadius: 2, topTrailingRadius: 2)
                    .fill(palette.primary.color)
                    .frame(width: max(center - half - Self.gap, 0), height: Self.track)
                UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2, bottomTrailingRadius: 8, topTrailingRadius: 8)
                    .fill(palette.secondaryContainer.color)
                    .frame(width: max(width - center - half - Self.gap, 0), height: Self.track)
                    .offset(x: center + half + Self.gap)
                Canvas { context, size in
                    for step in 0...count {
                        let x = inset + span * CGFloat(step) / CGFloat(count)
                        guard abs(x - center) > half + Self.gap else { continue }
                        let dot = CGRect(x: x - Self.tick / 2, y: (size.height - Self.tick) / 2, width: Self.tick, height: Self.tick)
                        let tone = x < center ? palette.secondaryContainer.color : palette.primary.color
                        context.fill(Path(ellipseIn: dot), with: .color(tone))
                    }
                }
                Capsule()
                    .fill(palette.primary.color)
                    .frame(width: half * 2, height: 44)
                    .offset(x: center - half)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, state, _ in state = true }
                    .onChanged { drag in
                        let fraction = min(max((drag.location.x - inset) / span, 0), 1)
                        let next = range.lowerBound + Int((fraction * CGFloat(count)).rounded())
                        if next != value { value = next }
                    }
            )
        }
        .frame(height: 48)
        .environment(\.layoutDirection, .leftToRight)
        .sensoryFeedback(.selection, trigger: value)
        .accessibilityRepresentation {
            Slider(
                value: Binding { Double(value) } set: { value = Int($0.rounded()) },
                in: Double(range.lowerBound)...Double(range.upperBound), step: 1
            ) { Text(title) }
            .accessibilityValue(String(value))
        }
    }
}
