import StadeUI
import SwiftUI
import WaultKit

private struct DialogCover<Card: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    let dismiss: (() -> Void)?
    @ViewBuilder let card: Card

    var body: some View {
        ZStack {
            Color.black.opacity(visible ? 0.32 : 0)
                .ignoresSafeArea()
                .onTapGesture { dismiss?() }
                .accessibilityHidden(true)
            card
                .scaleEffect(visible || reduceMotion ? 1 : 0.92)
                .opacity(visible ? 1 : 0)
        }
        .presentationBackground(.clear)
        .onAppear { withAnimation(.easeOut(duration: 0.18)) { visible = true } }
        .accessibilityAction(.escape) { dismiss?() }
    }
}

private struct DialogPresenter<Card: View>: ViewModifier {
    @Binding var isPresented: Bool
    let dismissable: Bool
    @ViewBuilder let card: () -> Card

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $isPresented) {
                DialogCover(dismiss: dismissable ? { isPresented = false } : nil, card: card)
            }
            .transaction(value: isPresented) { $0.disablesAnimations = true }
    }
}

struct AlertCard<Content: View, Actions: View>: View {
    @Environment(\.stadePalette) private var palette
    @State private var height: CGFloat?
    var icon: WaultIcon?
    let title: String
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let icon { Icon(icon).foregroundStyle(palette.onSurfaceVariant.color) }
                Text(title)
                    .typography(.headlineSmall)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(icon == nil ? .leading : .center)
                    .frame(maxWidth: .infinity, alignment: icon == nil ? .leading : .center)
                    .accessibilityAddTraits(.isHeader)
                content
                    .typography(.bodyMedium)
                    .foregroundStyle(palette.onSurfaceVariant.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions }
                    VStack(alignment: .trailing, spacing: 8) { actions }
                }
                .buttonStyle(.action(.text))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 8)
            }
            .padding(24)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: height)
        .foregroundStyle(palette.onBackground.color)
        .tint(palette.primary.color)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 28))
        .frame(maxWidth: 480)
        .padding(.horizontal, 24)
        .padding(.vertical, 24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dialog")
    }
}

private struct Confirmation: View {
    @Environment(\.strings) private var strings
    @Binding var isPresented: Bool
    var icon: WaultIcon?
    let title: String
    let message: String
    let confirm: String
    let action: () -> Void

    var body: some View {
        AlertCard(icon: icon, title: title) { Text(message) } actions: {
            Button(strings(.cancel)) { isPresented = false }.accessibilityIdentifier("dialogCancel")
            Button(confirm) {
                isPresented = false
                action()
            }
            .buttonStyle(.action(.textDestructive))
            .accessibilityIdentifier("dialogConfirm")
        }
    }
}

private struct Notice: View {
    @Environment(\.strings) private var strings
    @Binding var isPresented: Bool
    var icon: WaultIcon?
    let title: String
    let message: String?

    var body: some View {
        AlertCard(icon: icon, title: title) { if let message { Text(message) } } actions: {
            Button(strings(.close)) { isPresented = false }.accessibilityIdentifier("dialogClose")
        }
    }
}

extension View {
    func dialog(isPresented: Binding<Bool>, dismissable: Bool = true, @ViewBuilder card: @escaping () -> some View) -> some View {
        modifier(DialogPresenter(isPresented: isPresented, dismissable: dismissable, card: card))
    }

    func confirmation(
        _ title: String, message: String, icon: WaultIcon? = nil, isPresented: Binding<Bool>, confirm: String,
        action: @escaping () -> Void
    ) -> some View {
        dialog(isPresented: isPresented) {
            Confirmation(isPresented: isPresented, icon: icon, title: title, message: message, confirm: confirm, action: action)
        }
    }

    func notice(_ title: String, message: String? = nil, icon: WaultIcon? = nil, isPresented: Binding<Bool>) -> some View {
        dialog(isPresented: isPresented) { Notice(isPresented: isPresented, icon: icon, title: title, message: message) }
    }
}
