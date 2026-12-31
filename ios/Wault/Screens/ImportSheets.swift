import StadeUI
import SwiftUI
import UniformTypeIdentifiers
import WaultKit

enum ImportFile {
    private static let sizeLimit = 5 * 1024 * 1024

    static func text(at url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= sizeLimit,
              let contents = try? Data(contentsOf: url)
        else { return nil }
        if contents.starts(with: [0xff, 0xfe]) || contents.starts(with: [0xfe, 0xff]) { return String(data: contents, encoding: .utf16) }
        return String(data: contents, encoding: .utf8)
    }
}

struct CodeImportDialog: View {
    private static let shownLabels = 6

    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var preview: TotpImportPreview?
    @State private var choosesFile = false
    @State private var scans = CodeScanner.isSupported
    @State private var error: TextKey?
    @State private var importing = false
    @Binding var isPresented: Bool

    var body: some View {
        AlertCard(title: model.strings(.authenticatorImport)) {
            if let preview { summary(preview) } else { sources }
        } actions: {
            Button(model.strings(.cancel)) { isPresented = false }.accessibilityIdentifier("cancel")
            if preview == nil {
                Button(model.strings(.confirm)) { consider(text) }.disabled(text.isBlank).accessibilityIdentifier("importConfirm")
            } else {
                Button(model.strings(.importAction), action: save).disabled(importing).accessibilityIdentifier("save")
            }
        }
        .onChange(of: text) { error = nil }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.json, .plainText, .data]) { result in
            guard case .success(let url) = result else { return }
            if let contents = ImportFile.text(at: url) { consider(contents) } else { error = .authenticatorImportUnrecognised }
        }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.strings(.authenticatorImportBody)).typography(.bodySmall).padding(.bottom, 12)
            if scans {
                CodeScanner(instruction: .scanInstruction) { consider($0) }.frame(height: 220).padding(.bottom, 8)
            } else {
                OutlinedField(
                    title: model.strings(.authenticatorPastePlaceholder), text: $text, identifier: "importText", keyboard: .URL
                )
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) { choices }
                VStack(alignment: .leading, spacing: 0) { choices }
            }
            .buttonStyle(.action(.text))
            if let error { ErrorText(text: model.strings(error)).padding(.top, 8) }
        }
    }

    @ViewBuilder private var choices: some View {
        if scans {
            Button(model.strings(.authenticatorPaste)) { scans = false }.accessibilityIdentifier("importPaste")
        } else if CodeScanner.isSupported {
            Button(model.strings(.scanQr)) { scans = true }.accessibilityIdentifier("importScan")
        }
        QrImageButton { codes in if codes.isEmpty { error = .scanImageNoCode } else { consider(codes.joined(separator: "\n")) } }
        Button(model.strings(.importChooseFile)) { choosesFile = true }.accessibilityIdentifier("importCodeFile")
    }

    private func summary(_ preview: TotpImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.strings.text(
                "importPreview" + (preview.codes.count == 1 ? ".one" : ".other"), [preview.codes.count, preview.format.rawValue]
            ))
            if preview.skipped > 0 { Text(model.strings.plural(.importSkipped, preview.skipped)).typography(.bodySmall) }
            Text(preview.codes.prefix(Self.shownLabels).map(\.label).joined(separator: "\n"))
                .typography(.bodySmall)
                .accessibilityIdentifier("importLabels")
        }
    }

    private func consider(_ payload: String) {
        preview = TotpImport.preview(payload)
        error = preview != nil ? nil : TotpImport.isEncryptedBackup(payload) ? .importEncrypted : .authenticatorImportUnrecognised
    }

    private func save() {
        guard let codes = preview?.codes, !importing else { return }
        importing = true
        Task {
            if await model.perform({ try await $0.importCodes(codes) }) != nil { isPresented = false }
            importing = false
        }
    }
}

struct PasswordImportDialog: View {
    @Environment(AppModel.self) private var model
    @State private var importing = false
    let preview: VaultImportPreview
    let finish: (Int?) -> Void

    var body: some View {
        AlertCard(title: model.strings(.importTitle)) {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.strings.text(
                    "importItemsPreview" + (preview.records.count == 1 ? ".one" : ".other"),
                    [preview.records.count, preview.format.rawValue]
                ))
                if preview.skipped > 0 { Text(model.strings.plural(.importRowsSkipped, preview.skipped)).typography(.bodySmall) }
                if !preview.folderNames.isEmpty { Text(preview.folderNames.joined(separator: ", ")).typography(.bodySmall) }
                Text(model.strings(.importDeleteFile)).typography(.bodySmall)
            }
        } actions: {
            Button(model.strings(.cancel)) { finish(nil) }.accessibilityIdentifier("cancel")
            Button(model.strings(.importAction), action: save).disabled(importing).accessibilityIdentifier("save")
        }
    }

    private func save() {
        guard !importing else { return }
        importing = true
        Task {
            if let count = await model.perform({ try await $0.importRecords(preview) }) { finish(count) }
            importing = false
        }
    }
}
