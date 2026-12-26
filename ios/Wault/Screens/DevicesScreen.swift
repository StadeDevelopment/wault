import StadeUI
import SwiftUI
import WaultKit

struct DevicesScreen: View {
    private enum Dialog: Identifiable {
        case pairing
        case scanning
        case device(PairedDevice)

        var id: String {
            switch self {
            case .pairing: "pairing"
            case .scanning: "scanning"
            case .device(let device): device.id
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var dialog: Dialog?
    @State private var scanned: String?

    var body: some View {
        Screen {
            Text(model.strings(.syncScopeBody))
                .font(StadeFont.bodySmall)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .padding(.vertical, 12)
            RowButton(
                title: model.strings(.pairShowQr), subtitle: model.strings(.pairShowQrBody),
                systemImage: "qrcode", position: .top, identifier: "pairShow"
            ) {
                model.deviceLink.hostPairing()
                dialog = .pairing
            } trailing: { Chevron() }
            RowButton(
                title: model.strings(model.canJoinVault ? .pairJoinTitle : .pairAgainTitle),
                subtitle: model.strings(model.canJoinVault ? .pairJoinBody : .pairAgainBody),
                systemImage: "qrcode.viewfinder", position: .bottom, identifier: "pairScan"
            ) { dialog = .scanning } trailing: { Chevron() }
            StadeSectionLabel(model.strings(.devicesTitle))
            if model.devices.isEmpty {
                StadeEmptyState(systemImage: "ipad.and.iphone", title: model.strings(.devicesEmpty), message: "")
            }
            ForEach(Array(model.devices.enumerated()), id: \.element.id) { index, device in
                RowButton(
                    title: device.label, subtitle: status(of: device), systemImage: "laptopcomputer.and.iphone",
                    position: .at(index, of: model.devices.count), identifier: "device"
                ) { dialog = .device(device) } trailing: { Chevron() }
                .disabled(device.revoked)
            }
            if model.devices.contains(where: { !$0.revoked }) {
                Button(model.strings(.syncRetryNow)) { Task { await model.deviceLink.syncNow() } }
                    .buttonStyle(StadeFilledButtonStyle(.tonal))
                    .accessibilityIdentifier("syncNow")
                    .padding(.top, 12)
            }
        }
        .navigationTitle(model.strings(.devicesTitle))
        .sheet(item: $dialog, onDismiss: joinScanned) { dialog in
            switch dialog {
            case .pairing: PairingSheet()
            case .scanning:
                ScanSheet(
                    title: model.canJoinVault ? .pairJoinTitle : .pairAgainTitle, instruction: .pairScanInstruction, placeholder: .pairPastePlaceholder,
                    unrecognised: .pairCodeUnrecognised
                ) { codes in
                    guard let code = codes.first(where: DeviceLink.looksLikeCode) else { return false }
                    scanned = code
                    return true
                }
            case .device(let device): DeviceSheet(device: device)
            }
        }
    }

    private func joinScanned() {
        guard let code = scanned else { return }
        scanned = nil
        model.deviceLink.join(code)
        dialog = .pairing
    }

    private func status(of device: PairedDevice) -> String {
        if device.revoked { return model.strings(.deviceRevoked) }
        switch model.deviceLink.phases[device.id] {
        case .syncing: return model.strings(.syncStatusSyncing)
        case .noAddress: return model.strings(.syncStatusNoAddress)
        case .unreachable: return model.strings(.syncStatusUnreachable)
        case .rejected: return model.strings(.syncStatusRejected)
        case .succeeded, nil:
            guard device.lastSyncedAt > 0 else { return model.strings(.syncNever) }
            let moment = Date(timeIntervalSince1970: Double(device.lastSyncedAt) / 1000)
            return model.strings(.lastSynced, moment.formatted(date: .abbreviated, time: .shortened))
        }
    }
}

struct PairingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""

    private var link: DeviceLink { model.deviceLink }

    var body: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: 16) { content }.padding(.top, 12)
            }
            .navigationTitle(model.strings(.devicesTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.strings(link.stage.isRunning ? .cancel : .close)) { dismiss() }.accessibilityIdentifier("cancel")
                }
            }
        }
        .interactiveDismissDisabled(link.stage.isRunning)
        .onDisappear { link.cancelPairing() }
        .sensoryFeedback(trigger: link.stage) { _, stage in
            switch stage {
            case .done: .success
            case .failed, .enteringCode(_, true): .error
            default: nil
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch link.stage {
        case .idle, .preparing, .connecting: progress(.pairConnecting)
        case .working: progress(.pairWorking)
        case .showing(let code, let address): offer(code, address)
        case .confirming(let code):
            Text(model.strings(.pairVerifyTitle)).font(StadeFont.titleMedium)
            Text(grouped(code))
                .font(.system(.title, design: .monospaced).weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .accessibilityLabel(code.map(String.init).joined(separator: " "))
                .accessibilityIdentifier("pairingCode")
            Text(model.strings(.pairVerifyBody)).foregroundStyle(.secondary)
            Button(model.strings(.pairApprove)) { link.confirm(true) }
                .buttonStyle(StadeFilledButtonStyle())
                .accessibilityIdentifier("pairApprove")
        case .enteringCode(let attemptsLeft, let rejected):
            Text(model.strings(.pairEnterCodeTitle)).font(StadeFont.titleMedium)
            Text(model.strings(.pairEnterCodeBody)).foregroundStyle(.secondary)
            FieldText(title: model.strings(.pairEnterCodeLabel), text: $typed, identifier: "pairCode")
            if rejected { ErrorText(text: model.strings.plural(.pairEnterCodeRejected, attemptsLeft)) }
            Button(model.strings(.pairEnterCodeVerify)) {
                link.submit(code: typed)
                typed = ""
            }
            .buttonStyle(StadeFilledButtonStyle())
            .disabled(typed.isBlank)
            .accessibilityIdentifier("pairVerify")
        case .done(let label):
            StadeEmptyState(systemImage: "checkmark.circle", title: model.strings(.pairDone, label), message: model.strings(.syncScopeBody))
        case .failed(let failure):
            StadeEmptyState(systemImage: "exclamationmark.triangle", title: model.strings(failure.message), message: "")
        }
    }

    @ViewBuilder private func offer(_ code: String, _ address: String) -> some View {
        Text(model.strings(.pairShowThisCode))
        if let image = QrImage.encode(code) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 420)
                .clipShape(RoundedRectangle(cornerRadius: StadeRadius.large, style: .continuous))
                .frame(maxWidth: .infinity)
                .accessibilityElement()
                .accessibilityLabel(model.strings(.pairShowQr))
                .accessibilityIdentifier("pairingQr")
        }
        Text(model.strings(.pairAddress, address)).font(StadeFont.bodySmall).foregroundStyle(.secondary)
        Button(model.strings(.pairCopyCode)) { model.copy(code) }.buttonStyle(StadeFilledButtonStyle(.tonal))
        Label { Text(model.strings(.pairWaiting)) } icon: { ProgressView() }.foregroundStyle(.secondary)
    }

    private func progress(_ text: TextKey) -> some View {
        VStack(spacing: 16) {
            ProgressView()
            Text(model.strings(text)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }

    private func grouped(_ code: String) -> String {
        stride(from: 0, to: code.count, by: 4).map { String(code.dropFirst($0).prefix(4)) }.joined(separator: " ")
    }
}

private struct DeviceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var error: TextKey?
    @State private var confirmsRevocation = false
    @State private var working = false
    private let device: PairedDevice

    init(device: PairedDevice) {
        self.device = device
        _address = State(initialValue: device.address.flatMap(LanAddress.init).map { "\($0.host):\($0.port)" } ?? "")
    }

    var body: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: 12) {
                    FieldText(title: model.strings(.deviceAddress), text: $address, identifier: "deviceAddress", keyboard: .numbersAndPunctuation)
                    Text(model.strings(.deviceAddressBody)).font(StadeFont.bodySmall).foregroundStyle(.secondary)
                    if let error { ErrorText(text: model.strings(error)) }
                    Button(model.strings(.revokeDevice)) { confirmsRevocation = true }
                        .buttonStyle(StadeFilledButtonStyle(.destructive))
                        .accessibilityIdentifier("revokeDevice")
                        .padding(.top, 24)
                }
                .padding(.top, 12)
                .disabled(working)
            }
            .navigationTitle(device.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(model.strings(.cancel)) { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.strings(.save), action: save).disabled(working || address.isBlank).accessibilityIdentifier("save")
                }
            }
            .alert(model.strings(.revokeDeviceTitle), isPresented: $confirmsRevocation) {
                Button(model.strings(.revokeDevice), role: .destructive, action: revoke)
                Button(model.strings(.cancel), role: .cancel) {}
            } message: {
                Text(model.strings(.revokeDeviceBody))
            }
        }
        .interactiveDismissDisabled(working)
        .onChange(of: address) { error = nil }
    }

    private func save() {
        guard let parsed = LanAddress(address) else {
            error = .deviceAddressInvalid
            return
        }
        Task {
            guard await model.setAddress(parsed, of: device) else { return }
            dismiss()
        }
    }

    private func revoke() {
        working = true
        Task {
            let outcome = await model.revoke(device)
            working = false
            switch outcome {
            case .revoked: dismiss()
            case .needsMasterPassword: error = .revokeNeedsPassword
            case .incomplete: error = .revokeIncomplete
            case nil: break
            }
        }
    }
}

private extension PairingFailure {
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
