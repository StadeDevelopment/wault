import StadeUI
import SwiftUI
import WaultKit

struct OutlinedField: View {
    enum Kind {
        case plain
        case secret
        case multiline(Int)
    }

    @Environment(\.stadePalette) private var palette
    @Environment(\.strings) private var strings
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var isFocused: Bool
    @State private var revealed = false
    @State private var titleWidth: CGFloat = 0
    let title: String
    @Binding var text: String
    let identifier: String
    var kind = Kind.plain
    var keyboard = UIKeyboardType.default
    var capitalization = TextInputAutocapitalization.never
    var isInvalid = false
    var support: String?
    var shape = UnevenRoundedRectangle(cornerRadii: .init(topLeading: 8, bottomLeading: 8, bottomTrailing: 8, topTrailing: 8))
    var titleIsPlaceholder = false
    var isMonospaced = false
    var submitLabel = SubmitLabel.done
    var onSubmit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: isMultiline ? .top : .center, spacing: 0) {
                editor
                    .typography(isMonospaced ? .titleMedium : .bodyLarge, design: isMonospaced ? .monospaced : .default)
                    .foregroundStyle(palette.onBackground.color)
                    .focused($isFocused)
                    .textInputAutocapitalization(capitalization)
                    .autocorrectionDisabled()
                    .keyboardType(keyboard)
                    .textContentType(isSecret ? .oneTimeCode : nil)
                    .submitLabel(submitLabel)
                    .onSubmit(onSubmit)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier(identifier)
                    .background(alignment: .leading) { if !floats { resting } }
                    .padding(.top, max(16, labelHeight))
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isSecret { eye }
            }
            .padding(.leading, 16)
            .padding(.trailing, isSecret ? 0 : 16)
            .frame(minHeight: 56)
            .overlay { border }
            .overlay(alignment: .topLeading) { if floats, !titleIsPlaceholder { floating } }
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            .padding(.top, titleIsPlaceholder ? 0 : max(8, labelOverhang))
            if let support {
                Text(support)
                    .typography(.bodySmall)
                    .foregroundStyle(isInvalid ? palette.error.color : palette.onSurfaceVariant.color)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier(isInvalid ? "error" : identifier + ".support")
            }
        }
        .opacity(isEnabled ? 1 : 0.5)
        .animation(.easeOut(duration: 0.15), value: floats)
    }

    private var isSecret: Bool { if case .secret = kind { true } else { false } }
    private var isMultiline: Bool { if case .multiline = kind { true } else { false } }
    private var floats: Bool { !text.isEmpty || isFocused && !titleIsPlaceholder }

    private var labelOverhang: CGFloat { titleIsPlaceholder ? 0 : TypeStyle.labelMedium.size(at: typeSize) * 0.6 }
    private var labelHeight: CGFloat { titleIsPlaceholder ? 0 : UIFont.systemFont(ofSize: TypeStyle.labelMedium.size(at: typeSize), weight: .medium).lineHeight }

    private var accent: Color {
        isInvalid ? palette.error.color : isFocused ? palette.primary.color : palette.outline.color
    }

    @ViewBuilder private var editor: some View {
        switch kind {
        case .secret where !revealed: SecureField("", text: $text)
        case .plain, .secret: TextField("", text: $text)
        case .multiline(let lines): TextField("", text: $text, axis: .vertical).lineLimit(lines...max(lines, 14))
        }
    }

    private var resting: some View {
        Text(title)
            .typography(.bodyLarge)
            .foregroundStyle(isInvalid ? palette.error.color : palette.onSurfaceVariant.color)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxHeight: .infinity, alignment: isMultiline ? .top : .center)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var floating: some View {
        Text(title)
            .typography(.labelMedium)
            .foregroundStyle(isInvalid || isFocused ? accent : palette.onSurfaceVariant.color)
            .lineLimit(1)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = $0 }
            .alignmentGuide(.top) { $0[VerticalAlignment.center] }
            .padding(.leading, 16)
            .padding(.trailing, 16)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var border: some View {
        shape
            .strokeBorder(accent, lineWidth: isFocused ? 2 : 1)
            .mask {
                Rectangle()
                    .overlay(alignment: .topLeading) {
                        if floats, !titleIsPlaceholder {
                            Rectangle().frame(width: titleWidth + 8, height: 4).padding(.leading, 12).blendMode(.destinationOut)
                        }
                    }
                    .compositingGroup()
            }
            .allowsHitTesting(false)
    }

    private var eye: some View {
        Button {
            let wasFocused = isFocused
            withAnimation(.easeOut(duration: 0.18)) { revealed.toggle() }
            if wasFocused { Task { @MainActor in isFocused = true } }
        } label: {
            Icon(revealed ? .visibilityOff : .visibility, size: 22)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .contentTransition(.opacity)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings(revealed ? .hidePassword : .revealPassword))
        .accessibilityIdentifier(identifier + ".reveal")
    }
}

extension UnevenRoundedRectangle {
    static let fieldLeading = UnevenRoundedRectangle(topLeadingRadius: 28, bottomLeadingRadius: 28, bottomTrailingRadius: 4, topTrailingRadius: 4)
    static let fieldTrailing = UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4, bottomTrailingRadius: 28, topTrailingRadius: 28)
}

struct StrengthBar: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.strings) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entropyBits: Double

    init(entropyBits: Double) { self.entropyBits = entropyBits }

    init(password: String) { entropyBits = StrengthMeter.evaluate(password).entropyBits }

    var body: some View {
        let level = StrengthLevel(entropyBits: entropyBits)
        VStack(spacing: 6) {
            Capsule()
                .fill(palette.surfaceContainerHighest.color)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in Capsule().fill(level.tint).frame(width: proxy.size.width * level.fraction) }
                }
                .frame(height: 6)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    name(level)
                    Spacer(minLength: 8)
                    entropy
                }
                VStack(alignment: .leading, spacing: 2) {
                    name(level)
                    entropy
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.4), value: level)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings(level.label))
        .accessibilityValue(strings(.entropyBits, Int(entropyBits)))
    }

    private func name(_ level: StrengthLevel) -> some View {
        Text(strings(level.label)).typography(.labelMedium).foregroundStyle(level.tint)
    }

    private var entropy: some View {
        Text(strings(.entropyBits, Int(entropyBits))).typography(.labelSmall).foregroundStyle(palette.onSurfaceVariant.color)
    }
}

private extension StrengthLevel {
    var fraction: CGFloat {
        switch self {
        case .critical: 0.15
        case .weak: 0.35
        case .fair: 0.6
        case .strong: 0.82
        case .excellent: 1
        }
    }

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
