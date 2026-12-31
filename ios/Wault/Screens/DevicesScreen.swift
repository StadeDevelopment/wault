import StadeUI
import SwiftUI
import WaultKit

struct DevicesScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var editing: PairedDevice?
    @State private var revoking: PairedDevice?
    @State private var problem: TextKey?
    @State private var changesPassword = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar(title: model.strings(.devicesTitle), onBack: model.back) {
                if model.settings.syncsDevices, model.devices.contains(where: { !$0.revoked }) {
                    Button(model.strings(.syncRetryNow)) { Task { await model.deviceLink.syncNow() } }.accessibilityIdentifier("syncNow")
                }
                Button(model.strings(.pairDevice)) { model.push(.pair(joining: false)) }.accessibilityIdentifier("pairDevice")
            }
            Page(inset: 0) {
                if model.devices.isEmpty {
                    Text(model.strings(.devicesEmpty))
                        .typography(.bodyMedium)
                        .foregroundStyle(palette.onSurfaceVariant.color)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(32)
                }
                TimelineView(.periodic(from: .now, by: 30)) { timeline in
                    VStack(spacing: 0) { ForEach(model.devices) { row($0, now: timeline.date) } }
                }
            }
        }
        .dialog(isPresented: presence($editing)) {
            if let editing { AddressDialog(device: editing) { self.editing = nil } }
        }
        .confirmation(
            model.strings(.revokeDeviceTitle), message: model.strings(.revokeDeviceBody), isPresented: presence($revoking),
            confirm: model.strings(.confirm)
        ) { [revoking] in if let revoking { revoke(revoking) } }
        .notice(model.strings(.revokeDevice), message: problem.map { model.strings($0) }, isPresented: presence($problem))
        .dialog(isPresented: $changesPassword, dismissable: false) { MasterPasswordDialog(isPresented: $changesPassword) }
    }

    private func presence<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding { value.wrappedValue != nil } set: { if !$0 { value.wrappedValue = nil } }
    }

    private func row(_ device: PairedDevice, now: Date) -> some View {
        HStack(spacing: 8) {
            Button { editing = device } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.label).typography(.bodyLarge)
                    Text(
                        device.lastSyncedAt == 0
                            ? model.strings(.syncNever)
                            : model.strings(.lastSynced, model.strings.elapsed(since: device.lastSyncedAt, now: now))
                    )
                    .typography(.bodyMedium)
                    .foregroundStyle(palette.onSurfaceVariant.color)
                    if let problem = problem(of: device) {
                        Text(model.strings(problem))
                            .typography(.bodySmall)
                            .foregroundStyle(problem == .syncStatusSyncing ? palette.onSurfaceVariant.color : palette.error.color)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(device.revoked)
            .accessibilityIdentifier("device")
            if !device.revoked {
                Button(model.strings(.revokeDevice)) { revoking = device }
                    .buttonStyle(.action(.textDestructive))
                    .accessibilityIdentifier("revokeDevice")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
    }

    private func problem(of device: PairedDevice) -> TextKey? {
        if device.revoked { return .deviceRevoked }
        return switch model.deviceLink.phases[device.id] {
        case .syncing: .syncStatusSyncing
        case .noAddress: .syncStatusNoAddress
        case .unreachable: .syncStatusUnreachable
        case .rejected: .syncStatusRejected
        case .succeeded, nil: nil
        }
    }

    private func revoke(_ device: PairedDevice) {
        guard !model.settings.needsNewMasterPassword else {
            changesPassword = true
            return
        }
        Task {
            switch await model.revoke(device) {
            case .needsMasterPassword: problem = .revokeNeedsPassword
            case .incomplete: problem = .revokeIncomplete
            case .revoked, nil: break
            }
        }
    }
}

private struct AddressDialog: View {
    @Environment(AppModel.self) private var model
    @State private var address: String
    @State private var isInvalid = false
    private let device: PairedDevice
    private let close: () -> Void

    init(device: PairedDevice, close: @escaping () -> Void) {
        self.device = device
        self.close = close
        _address = State(initialValue: device.address.flatMap(LanAddress.init).map { "\($0.host):\($0.port)" } ?? "")
    }

    var body: some View {
        AlertCard(title: device.label) {
            OutlinedField(
                title: model.strings(.deviceAddress), text: $address, identifier: "deviceAddress", keyboard: .numbersAndPunctuation,
                isInvalid: isInvalid, support: model.strings(isInvalid ? .deviceAddressInvalid : .deviceAddressBody), onSubmit: save
            )
        } actions: {
            Button(model.strings(.cancel), action: close).accessibilityIdentifier("cancel")
            Button(model.strings(.save), action: save).disabled(address.isBlank).accessibilityIdentifier("save")
        }
        .onChange(of: address) { isInvalid = false }
    }

    private func save() {
        guard let parsed = LanAddress(address) else {
            isInvalid = true
            return
        }
        Task { if await model.setAddress(parsed, of: device) { close() } }
    }
}
