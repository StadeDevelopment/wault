import StadeUI
import SwiftUI
import WaultKit

private struct BarIntro: Equatable {
    var reveal = 1.0
    var fall = 1.0
    var impact = 0.0
}

struct HomeActionBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var intro = BarIntro()

    var body: some View {
        BarBody(selected: Double(model.tab.rawValue), reveal: intro.reveal, fall: intro.fall, impact: intro.impact)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .onAppear(perform: play)
    }

    private func play() {
        guard !model.playedBarIntro else { return }
        model.playedBarIntro = true
        guard !reduceMotion else { return }
        intro = BarIntro(reveal: 0, fall: 0)
        withAnimation(.timingCurve(0.45, 0, 0.15, 1, duration: 1.15)) { intro.reveal = 1 } completion: {
            withAnimation(.timingCurve(0.5, 0, 0.9, 0.62, duration: 0.36)) { intro.fall = 1 } completion: {
                withAnimation(.linear(duration: 0.09)) { intro.impact = 1 } completion: {
                    withAnimation(.spring(duration: 0.6, bounce: 0.5)) { intro.impact = 0 }
                }
            }
        }
    }
}

private struct BarBody: View, Animatable {
    @Environment(\.stadePalette) private var palette
    var selected: Double
    var reveal: Double
    var fall: Double
    var impact: Double

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get { AnimatablePair(AnimatablePair(selected, reveal), AnimatablePair(fall, impact)) }
        set {
            selected = newValue.first.first
            reveal = newValue.first.second
            fall = newValue.second.first
            impact = newValue.second.second
        }
    }

    var body: some View {
        let count = HomeTab.allCases.count
        HStack(spacing: 0) {
            ForEach(HomeTab.allCases, id: \.self) { tab in
                BarItem(tab: tab, appear: Self.appear(tab.rawValue, count, reveal)).frame(maxWidth: .infinity)
            }
        }
        .background { GeometryReader { pill(in: $0.size, count: count) } }
        .padding(8)
        .background {
            GeometryReader { proxy in
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay { Capsule().fill(palette.surfaceContainerHigh.color.opacity(0.66)) }
                    .overlay { Capsule().strokeBorder(palette.outlineVariant.color.opacity(0.5), lineWidth: 1) }
                    .frame(width: proxy.size.width * (0.1 + 0.9 * reveal))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private func pill(in size: CGSize, count: Int) -> some View {
        if reveal > 0.999, fall > 0.001 {
            let slot = size.width / CGFloat(count)
            let stretch = 1 + 0.42 * (1 - fall)
            let height = size.height * stretch * (1 - 0.34 * impact)
            let width = slot / stretch * (1 + 0.34 * 0.55 * impact)
            let capsule = height / 2, inner = min(20, capsule)
            let start = inner + (capsule - inner) * (1 - min(max(selected, 0), 1))
            let end = inner + (capsule - inner) * (1 - min(max(Double(count - 1) - selected, 0), 1))
            let shape = UnevenRoundedRectangle(
                topLeadingRadius: start, bottomLeadingRadius: start, bottomTrailingRadius: end, topTrailingRadius: end
            )
            shape
                .fill(palette.onBackground.color.opacity(0.10 * fall))
                .overlay { shape.stroke(palette.onBackground.color.opacity(0.14 * fall), lineWidth: 1) }
                .frame(width: width, height: height)
                .position(x: slot * (selected + 0.5), y: size.height / 2 - (1 - fall) * size.height * 2.2)
        }
    }

    private static func appear(_ index: Int, _ count: Int, _ reveal: Double) -> Double {
        let center = Double(count - 1) / 2
        let start = 0.30 + 0.34 * abs(Double(index) - center) / max(center, 0.001)
        return min(max((reveal - start) / 0.36, 0), 1)
    }
}

private struct BarItem: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let tab: HomeTab
    let appear: Double

    var body: some View {
        let isSelected = model.tab == tab
        let past = appear - 1
        let pop = 1 + 3.4 * past * past * past + 2.4 * past * past
        Button { model.select(tab) } label: {
            VStack(spacing: 3) {
                Icon(tab.icon(selected: isSelected), size: 21)
                Text(model.strings(tab.title)).typography(.labelSmall).lineLimit(1).minimumScaleFactor(0.5)
            }
            .foregroundStyle(isSelected ? palette.onBackground.color : palette.onSurfaceVariant.color)
            .padding(.horizontal, 2)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.92))
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .opacity(min(appear * 2, 1))
        .scaleEffect(0.2 + 0.8 * pop)
        .offset(y: (1 - pop) * 26)
        .rotationEffect(.degrees((1 - pop) * 22))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(tab.identifier)
        .accessibilityShowsLargeContentViewer { Text(model.strings(tab.title)) }
    }
}

struct CreateAction: Identifiable {
    let label: String
    let icon: WaultIcon
    let perform: () -> Void
    var id: String { label }
}

struct CreateMenu: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.strings) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isOpen: Bool
    let actions: [CreateAction]
    let bottom: CGFloat

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.black
                .opacity(isOpen ? 0.55 : 0)
                .ignoresSafeArea()
                .allowsHitTesting(isOpen)
                .onTapGesture { isOpen = false }
                .animation(.linear(duration: 0.22), value: isOpen)
                .accessibilityHidden(true)
            VStack(alignment: .trailing, spacing: 10) {
                if isOpen {
                    ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                        item(action).transition(.asymmetric(insertion: motion.animation(opening(index)), removal: motion.animation(closing(index))))
                    }
                }
                button.padding(.top, 6)
            }
            .padding(.trailing, 20)
            .padding(.bottom, bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { isOpen = false }
    }

    private var motion: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.82, anchor: UnitPoint(x: 0.85, y: 0.5))).combined(with: .offset(y: 28))
    }

    private func opening(_ index: Int) -> Animation {
        .timingCurve(0.2, 1.4, 0.4, 1, duration: 0.3).delay(Double(actions.count - 1 - index) * 0.045)
    }

    private func closing(_ index: Int) -> Animation {
        .timingCurve(0.4, 0, 1, 1, duration: 0.17).delay(Double(index) * 0.028)
    }

    private func item(_ action: CreateAction) -> some View {
        Button {
            isOpen = false
            action.perform()
        } label: {
            HStack(spacing: 14) {
                Icon(action.icon, size: 22)
                Text(action.label).typography(.titleMedium)
            }
            .foregroundStyle(palette.onBackground.color)
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .background(palette.surfaceContainerHigh.color, in: Capsule())
            .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
            .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle(scale: 0.94))
    }

    private var button: some View {
        Button { isOpen.toggle() } label: {
            Icon(.add, size: 26)
                .rotationEffect(.degrees(isOpen ? 135 : 0))
                .foregroundStyle(isOpen ? palette.onPrimary.color : palette.onPrimaryContainer.color)
                .frame(width: 56, height: 56)
                .background(isOpen ? palette.primary.color : palette.primaryContainer.color, in: Circle())
                .shadow(color: .black.opacity(0.2), radius: 5, y: 3)
                .contentShape(Circle())
                .animation(.easeInOut(duration: 0.24), value: isOpen)
        }
        .buttonStyle(PressScaleStyle(scale: 0.92))
        .accessibilityLabel(strings(.addItem))
        .accessibilityIdentifier("addItem")
    }
}
