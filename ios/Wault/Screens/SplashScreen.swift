import StadeUI
import SwiftUI
import WaultKit

struct SplashScreen: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.strings) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = false
    @State private var leaving = false
    let finish: () -> Void

    var body: some View {
        let still = started || reduceMotion
        VStack(spacing: 18) {
            HStack(spacing: 18) {
                WaultMark.shape
                    .fill(palette.background.color)
                    .frame(width: 40, height: 40)
                    .frame(width: 64, height: 64)
                    .background(palette.onBackground.color, in: RoundedRectangle(cornerRadius: 20))
                    .scaleEffect(still ? 1 : 0.55)
                    .rotationEffect(.degrees(still ? 0 : -14))
                    .animation(.spring(response: 0.44, dampingFraction: 0.5), value: started)
                    .opacity(started ? 1 : 0)
                    .animation(.linear(duration: 0.52), value: started)
                Text(verbatim: "Wault")
                    .font(.system(size: 44, weight: .semibold))
                    .tracking(-1)
                    .foregroundStyle(palette.onBackground.color)
                    .offset(x: still ? 0 : -26)
                    .animation(Self.settle(0.46).delay(0.23), value: started)
                    .opacity(started ? 1 : 0)
                    .animation(.linear(duration: 0.46).delay(0.23), value: started)
            }
            HStack(spacing: 8) {
                VectorMark.stade.fill(palette.onSurfaceVariant.color).frame(width: 18, height: 18)
                Text(strings(.byStade)).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color)
            }
            .offset(x: still ? 0 : 64)
            .animation(Self.settle(0.54).delay(0.76), value: started)
            .opacity(started ? 1 : 0)
            .animation(.linear(duration: 0.54).delay(0.76), value: started)
        }
        .scaleEffect(leaving && !reduceMotion ? 1.06 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .opacity(leaving ? 0 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Wault"))
        .accessibilityIdentifier("splash")
        .task {
            started = true
            try? await Task.sleep(for: .milliseconds(1720))
            withAnimation(Self.settle(0.34)) { leaving = true }
            try? await Task.sleep(for: .milliseconds(340))
            finish()
        }
    }

    private static func settle(_ duration: Double) -> Animation { .timingCurve(0.22, 1, 0.36, 1, duration: duration) }
}
