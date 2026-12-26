import AVFoundation
import PhotosUI
import StadeUI
import SwiftUI
import WaultKit

struct ScanSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access = CameraAccess.current
    @State private var selection: PhotosPickerItem?
    @State private var pasted = ""
    @State private var error: TextKey?
    let title: TextKey
    let instruction: TextKey
    let placeholder: TextKey
    let unrecognised: TextKey
    let accept: ([String]) -> Bool

    var body: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: 12) {
                    camera
                    if let error { ErrorText(text: model.strings(error)) }
                    let choose = model.strings(.scanChooseImage)
                    PhotosPicker(selection: $selection, matching: .images) { Label(choose, systemImage: "photo") }
                    .buttonStyle(StadeFilledButtonStyle(.tonal))
                    .accessibilityIdentifier("scanImage")
                    FieldText(title: model.strings(placeholder), text: $pasted, identifier: "scanText", keyboard: .URL, multiline: true)
                    Button(model.strings(.confirm)) { submit([pasted], failure: unrecognised) }
                        .buttonStyle(StadeFilledButtonStyle())
                        .disabled(pasted.isBlank)
                        .accessibilityIdentifier("scanConfirm")
                }
                .padding(.top, 12)
            }
            .navigationTitle(model.strings(title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.strings(.cancel)) { dismiss() }.accessibilityIdentifier("scanCancel")
                }
            }
        }
        .task {
            guard access == .undecided else { return }
            access = await AVCaptureDevice.requestAccess(for: .video) ? .allowed : .denied
        }
        .onChange(of: selection) { _, item in
            guard let item else { return }
            selection = nil
            Task { await read(item) }
        }
        .onChange(of: pasted) { error = nil }
    }

    @ViewBuilder private var camera: some View {
        switch access {
        case .allowed:
            Text(model.strings(instruction)).foregroundStyle(.secondary)
            CameraScanner { submit([$0], failure: unrecognised) }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: StadeRadius.large, style: .continuous))
                .accessibilityLabel(model.strings(instruction))
        case .undecided:
            ProgressView().frame(maxWidth: .infinity, minHeight: 120).accessibilityLabel(model.strings(.loading))
        case .denied:
            Text(model.strings(.scanCameraDenied)).foregroundStyle(.secondary)
            Button(model.strings(.scanOpenSettings)) {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .frame(minHeight: 44)
        case .missing:
            Text(model.strings(.scanNoCamera)).foregroundStyle(.secondary).accessibilityIdentifier("scanNoCamera")
        }
    }

    private func read(_ item: PhotosPickerItem) async {
        let data = try? await item.loadTransferable(type: Data.self)
        let codes = await Task.detached { data.map(QrImage.payloads) ?? [] }.value
        if codes.isEmpty { error = .scanImageNoCode } else { submit(codes, failure: unrecognised) }
    }

    private func submit(_ codes: [String], failure: TextKey) {
        if accept(codes) { dismiss() } else { error = failure }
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
