import AVFoundation
import PhotosUI
import StadeUI
import SwiftUI
import WaultKit

struct CodeScanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.openURL) private var openURL
    @State private var access = CameraAccess.current
    let instruction: TextKey
    let onCode: @MainActor (String) -> Void

    static var isSupported: Bool { CameraAccess.current != .missing }

    var body: some View {
        content
            .typography(.bodyMedium)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.surfaceContainer.color)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .task {
                guard access == .undecided else { return }
                access = await AVCaptureDevice.requestAccess(for: .video) ? .allowed : .denied
            }
    }

    @ViewBuilder private var content: some View {
        switch access {
        case .allowed: CameraScanner(onCode: onCode).accessibilityLabel(model.strings(instruction))
        case .undecided: ProgressView().accessibilityLabel(model.strings(.loading))
        case .denied:
            VStack(spacing: 8) {
                Text(model.strings(.scanCameraDenied))
                Button(model.strings(.scanOpenSettings)) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.action(.text))
            }
            .padding(16)
        case .missing: Text(model.strings(.scanNoCamera)).padding(16).accessibilityIdentifier("scanNoCamera")
        }
    }
}

struct QrImageButton: View {
    @Environment(AppModel.self) private var model
    @State private var selection: PhotosPickerItem?
    let onCodes: @MainActor ([String]) -> Void

    var body: some View {
        let title = model.strings(.authenticatorPickImage)
        PhotosPicker(selection: $selection, matching: .images) { Text(title) }
            .buttonStyle(.action(.text))
            .accessibilityIdentifier("scanImage")
            .onChange(of: selection) { _, item in
                guard let item else { return }
                selection = nil
                Task {
                    let data = try? await item.loadTransferable(type: Data.self)
                    onCodes(await Task.detached { data.map(QrImage.payloads) ?? [] }.value)
                }
            }
    }
}

struct ScanDialog: View {
    @Environment(AppModel.self) private var model
    @State private var scans = CodeScanner.isSupported
    @State private var pasted = ""
    @State private var error: TextKey?
    @Binding var isPresented: Bool
    let placeholder: TextKey
    let unrecognised: TextKey
    let accept: ([String]) -> Bool

    var body: some View {
        AlertCard(title: model.strings(.scanQr)) {
            VStack(alignment: .leading, spacing: 8) {
                if scans {
                    Text(model.strings(.scanInstruction)).typography(.bodySmall)
                    CodeScanner(instruction: .scanInstruction) { submit([$0]) }.frame(height: 220)
                } else {
                    if !CodeScanner.isSupported { Text(model.strings(.scanNoCamera)).accessibilityIdentifier("scanNoCamera") }
                    OutlinedField(title: model.strings(placeholder), text: $pasted, identifier: "scanText", keyboard: .URL)
                }
                HStack(spacing: 0) {
                    if scans {
                        Button(model.strings(.authenticatorPaste)) { scans = false }.accessibilityIdentifier("scanPaste")
                    } else if CodeScanner.isSupported {
                        Button(model.strings(.scanQr)) { scans = true }
                    }
                    QrImageButton { codes in if codes.isEmpty { error = .scanImageNoCode } else { submit(codes) } }
                }
                .buttonStyle(.action(.text))
                if let error { ErrorText(text: model.strings(error)) }
            }
        } actions: {
            Button(model.strings(.cancel)) { isPresented = false }.accessibilityIdentifier("scanCancel")
            Button(model.strings(.confirm)) { submit([pasted]) }.disabled(pasted.isBlank).accessibilityIdentifier("scanConfirm")
        }
        .onChange(of: pasted) { error = nil }
    }

    private func submit(_ codes: [String]) {
        if accept(codes) { isPresented = false } else { error = unrecognised }
    }
}

private enum CameraAccess {
    case missing
    case undecided
    case allowed
    case denied

    static var current: CameraAccess {
        guard AVCaptureDevice.default(for: .video) != nil else { return .missing }
        return switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: .allowed
        case .notDetermined: .undecided
        default: .denied
        }
    }
}

private struct CameraScanner: UIViewRepresentable {
    let onCode: @MainActor (String) -> Void

    func makeCoordinator() -> CodeReceiver { CodeReceiver(onCode) }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.feed.start(delivering: context.coordinator)
        view.preview.session = view.feed.session
        view.preview.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}

    static func dismantleUIView(_ view: PreviewView, coordinator: CodeReceiver) { view.feed.stop() }

    final class PreviewView: UIView {
        let feed = CameraFeed()
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    @MainActor
    final class CodeReceiver: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        private let onCode: @MainActor (String) -> Void
        private var last: String?

        init(_ onCode: @escaping @MainActor (String) -> Void) { self.onCode = onCode }

        nonisolated func metadataOutput(
            _ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection
        ) {
            guard let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
            MainActor.assumeIsolated {
                guard code != last else { return }
                last = code
                onCode(code)
            }
        }
    }
}

private final class CameraFeed: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "dev.stade.wault.camera")

    func start(delivering receiver: any AVCaptureMetadataOutputObjectsDelegate & Sendable) {
        queue.async { [self] in
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input)
            else { return }
            let output = AVCaptureMetadataOutput()
            session.addInput(input)
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(receiver, queue: .main)
            guard output.availableMetadataObjectTypes.contains(.qr) else { return }
            output.metadataObjectTypes = [.qr]
            session.startRunning()
        }
    }

    func stop() {
        queue.async { [self] in session.stopRunning() }
    }
}
