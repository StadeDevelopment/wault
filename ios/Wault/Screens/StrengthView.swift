import StadeUI
import SwiftUI
import WaultKit

struct StrengthView: View {
    @Environment(AppModel.self) private var model
    let entropyBits: Double

    var body: some View {
        let level = StrengthLevel(entropyBits: entropyBits)
        StadeMeter(
            fraction: min(entropyBits / 100, 1),
            tint: level.tint,
            label: model.strings(level.label),
            detail: model.strings(.entropyBits, Int(entropyBits))
        )
    }
}
