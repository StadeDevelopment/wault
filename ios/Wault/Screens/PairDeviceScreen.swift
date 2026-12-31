import StadeUI
import SwiftUI
import WaultKit

struct PairDeviceScreen: View {
    private static let codeLength = 16

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var joins: Bool
    @State private var scans: Bool
    @State private var pasted = ""
    @State private var typed = ""
    @State private var isUnrecognised = false
    private let joinsNewVault: Bool

    init(joinsNewVault: Bool) {
        self.joinsNewVault = joinsNewVault
        _joins = State(initialValue: joinsNewVault)
        _scans = State(initialValue: CodeScanner.isSupported)
    }

    private var link: DeviceLink { model.deviceLink }

    var body: some View {
        VStack(spacing: 0) {
            TopBar(title: model.strings(.pairTitle), onBack: leave) { EmptyView() }
            GeometryReader { proxy in
                Page(inset: 20) {
                    VStack(spacing: 0) { content(proxy.size) }
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 12)
                }
            }
        }
        .onAppear { if !joins, link.stage == .idle { link.hostPairing() } }
        .onDisappear { link.cancelPairing() }
        .onChange(of: link.stage) { _, stage in
            typed = ""
            if case .done = stage { finish() }
        }
        .sensoryFeedback(trigger: link.stage) { _, stage in
            switch stage {
            case .done: .success
            case .failed, .enteringCode(_, true): .error
            default: nil
            }
        }
    }

    @ViewBuilder private func content(_ size: CGSize) -> some View {
        switch link.stage {
        case .confirming(let code): confirmation(code)
        case .enteringCode(let attemptsLeft, let rejected): entry(attemptsLeft, rejected)
        case .preparing, .connecting: progress(.pairConnecting)
        case .working: progress(.pairWorking)
        case .done(let label):
            Text(model.strings(.pairDone, label)).typography(.titleMedium).padding(.top, 48).accessibilityIdentifier("pairDone")
        case .failed(let failure):
            ErrorText(text: model.strings(failure.message)).padding(.top, 32)
            Button(model.strings(.pairRetry)) {
                link.cancelPairing()
                if !joins { link.hostPairing() }
            }
            .buttonStyle(.action())
            .accessibilityIdentifier("pairRetry")
            .padding(.top, 16)
        case .showing(let code, let address): offer(code, address, side: min(size.width * 0.85, size.height * 0.6))
        case .idle: if joins { join } else { ProgressView().padding(.top, 48) }
        }
    }

    @ViewBuilder private func confirmation(_ code: String) -> some View {
        Text(model.strings(.pairVerifyTitle)).typography(.titleMedium).accessibilityAddTraits(.isHeader)
        Text(code.chunked(3))
            .typography(.titleLarge, design: .monospaced)
            .accessibilityLabel(code.spelled)
            .accessibilityIdentifier("pairingCode")
            .padding(.top, 16)
        muted(.pairVerifyBody).padding(.top, 12)
        choices(approve: .pairApprove, identifier: "pairApprove", isEnabled: true) { link.confirm(true) } cancel: { link.confirm(false) }
    }

    @ViewBuilder private func entry(_ attemptsLeft: Int, _ rejected: Bool) -> some View {
        Text(model.strings(.pairEnterCodeTitle)).typography(.titleMedium).accessibilityAddTraits(.isHeader)
        muted(.pairEnterCodeBody).padding(.top, 12)
        OutlinedField(
            title: model.strings(.pairEnterCodeLabel),
            text: Binding { typed } set: { typed = String($0.prefix(32)) }, identifier: "pairCode", isMonospaced: true
        )
        .multilineTextAlignment(.leading)
        .padding(.top, 8)
        if rejected { ErrorText(text: model.strings.plural(.pairEnterCodeRejected, attemptsLeft)).padding(.top, 8) }
        choices(
            approve: .pairEnterCodeVerify, identifier: "pairVerify",
            isEnabled: typed.count { $0.isLetter || $0.isNumber } >= Self.codeLength
        ) { link.submit(code: typed) } cancel: { link.confirm(false) }
    }

    private func choices(
        approve: TextKey, identifier: String, isEnabled: Bool, accept: @escaping () -> Void, cancel: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Button(model.strings(.pairMismatch), action: cancel)
                .buttonStyle(.action(.outlined, fills: true))
                .accessibilityIdentifier("pairDecline")
            Button(model.strings(approve), action: accept)
                .buttonStyle(.action(.filled, fills: true))
                .disabled(!isEnabled)
                .accessibilityIdentifier(identifier)
        }
        .padding(.top, 24)
    }

    @ViewBuilder private func offer(_ code: String, _ address: String?, side: CGFloat) -> some View {
        muted(.pairShowThisCode)
        if let image = QrImage.encode(code) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .aspectRatio(1, contentMode: .fit)
                .frame(width: side, height: side)
                .accessibilityElement()
                .accessibilityLabel(model.strings(.pairShowQr))
                .accessibilityIdentifier("pairingQr")
                .padding(.top, 20)
        }
        VStack(spacing: 4) {
            Text(model.strings(.pairWaiting))
            if let address { Text(model.strings(.pairAddress, address)) }
        }
        .typography(.labelMedium)
        .foregroundStyle(palette.onSurfaceVariant.color)
        .padding(.top, 16)
        Button(model.strings(.pairCopyCode)) { model.copy(code) }
            .buttonStyle(.action(.text))
            .accessibilityIdentifier("pairCopy")
        Button(model.strings(.pairScanQr)) {
            joins = true
            scans = CodeScanner.isSupported
            link.cancelPairing()
        }
        .buttonStyle(.action(.outlined))
        .accessibilityIdentifier("pairScan")
    }

    @ViewBuilder private var join: some View {
        if !joinsNewVault {
            Button(model.strings(.pairShowQr)) {
                joins = false
                link.hostPairing()
            }
            .buttonStyle(.action(.outlined))
            .accessibilityIdentifier("pairShow")
        }
        if CodeScanner.isSupported {
            SegmentedChoice(
                options: [(true, model.strings(.pairScanTab), "pairScanTab"), (false, model.strings(.pairPasteInstead), "pairPasteTab")],
                selection: $scans
            )
            .padding(.bottom, 16)
        } else {
            muted(.pairNoCameraHere).padding(.vertical, 12)
        }
        if scans {
            muted(.pairScanInstruction)
            CodeScanner(instruction: .pairScanInstruction) { submit([$0]) }.aspectRatio(1, contentMode: .fit).padding(.top, 12)
        } else {
            OutlinedField(
                title: model.strings(.pairPastePlaceholder), text: $pasted, identifier: "scanText", kind: .multiline(3)
            )
            .multilineTextAlignment(.leading)
            .onChange(of: pasted) { isUnrecognised = false }
            Button(model.strings(.pairJoinAction)) { submit([pasted]) }
                .buttonStyle(.action(.filled, fills: true))
                .disabled(pasted.isBlank)
                .accessibilityIdentifier("scanConfirm")
                .padding(.top, 12)
        }
        if isUnrecognised { ErrorText(text: model.strings(.pairCodeUnrecognised)).padding(.top, 8) }
        QrImageButton(onCodes: submit).padding(.top, 8)
        Button(model.strings(.cancel), action: leave).buttonStyle(.action(.text)).accessibilityIdentifier("scanCancel")
    }

    private func submit(_ codes: [String]) {
        guard let code = codes.first(where: DeviceLink.looksLikeCode) else {
            isUnrecognised = true
            return
        }
        isUnrecognised = false
        link.join(code.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func leave() {
        link.cancelPairing()
        model.back()
    }

    private func finish() {
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard case .done = link.stage else { return }
            model.showVault()
        }
    }

    private func progress(_ text: TextKey) -> some View {
        VStack(spacing: 16) {
            ProgressView()
            muted(text)
        }
        .padding(.top, 48)
    }

    private func muted(_ text: TextKey) -> some View {
        Text(model.strings(text)).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color)
    }
}

extension PairingFailure {
    var message: TextKey {
        switch self {
        case .unrecognisedCode: .pairCodeUnrecognised
        case .updateRequired: .pairFailedUpdate
        case .noNetwork: .pairFailedNetwork
        case .unreachable: .pairFailedUnreachable
        case .declined: .pairFailedDeclined
        case .peerDeclined: .pairFailedPeerDeclined
        case .timedOut: .pairFailedTimedOut
        case .notEligible: .pairFailedNotEligible
        case .removedHere: .pairFailedRemovedHere
        case .vaultNotEmpty: .pairJoinUnavailable
        case .differentKey: .pairFailedDifferentKey
        case .interrupted: .pairFailedInterrupted
        }
    }
}
