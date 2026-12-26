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

struct CodeImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var preview: TotpImportPreview?
    @State private var choosesFile = false
    @State private var scans: Bool
    @State private var error: TextKey?
    @State private var imported: Int?

    init(startsScanning: Bool = false) { _scans = State(initialValue: startsScanning) }

    var body: some View {
        ImportLayout(
            title: .authenticatorImport, imported: imported.map { model.strings.plural(.authenticatorImported, $0) },
            canImport: preview != nil, save: save
        ) {
            Text(model.strings(.authenticatorImportBody)).foregroundStyle(.secondary)
            FieldText(
                title: model.strings(.authenticatorPastePlaceholder), text: $text,
                identifier: "importText", keyboard: .URL, multiline: true
            )
            Button { scans = true } label: { Label(model.strings(.scanQr), systemImage: "qrcode.viewfinder") }
                .buttonStyle(StadeFilledButtonStyle(.tonal))
                .accessibilityIdentifier("importScan")
            Button(model.strings(.importChooseFile)) { choosesFile = true }
                .buttonStyle(StadeFilledButtonStyle(.tonal))
            if let error { ErrorText(text: model.strings(error)) }
            if let preview { summary(preview) }
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.json, .plainText, .data]) { result in
            guard case .success(let url) = result else { return }
            if let contents = ImportFile.text(at: url) {
                recognise(contents)
            } else {
                preview = nil
                error = .authenticatorImportUnrecognised
            }
        }
        .onChange(of: text) { recognise(text) }
        .sheet(isPresented: $scans) {
            ScanSheet(
                title: .scanQr, instruction: .scanInstruction, placeholder: .authenticatorPastePlaceholder,
                unrecognised: .authenticatorImportUnrecognised
            ) { codes in
                let payload = codes.joined(separator: "\n")
                guard TotpImport.preview(payload) != nil else { return false }
                text = payload
                return true
            }
        }
    }

    @ViewBuilder private func summary(_ preview: TotpImportPreview) -> some View {
        StadeSectionLabel(preview.codes.count == 1
            ? model.strings.text("importPreview.one", [1, preview.format.rawValue])
            : model.strings.text("importPreview.other", [preview.codes.count, preview.format.rawValue]))
        VStack(spacing: 2) {
            ForEach(Array(preview.codes.enumerated()), id: \.offset) { index, code in
                StadeRow(title: code.label, systemImage: ItemType.authenticator.symbol, position: .at(index, of: preview.codes.count))
            }
        }
        if preview.skipped > 0 { ErrorText(text: model.strings.plural(.importSkipped, preview.skipped)) }
    }

    private func recognise(_ payload: String) {
        preview = TotpImport.preview(payload)
        error = preview != nil || payload.isBlank ? nil
            : TotpImport.isEncryptedBackup(payload) ? .importEncrypted : .authenticatorImportUnrecognised
    }

    private func save() {
        guard let codes = preview?.codes else { return }
        Task { imported = await model.perform { try await $0.importCodes(codes) } }
    }
}

struct PasswordImportSheet: View {
    @Environment(AppModel.self) private var model
    @State private var preview: VaultImportPreview?
    @State private var choosesFile = false
    @State private var error: TextKey?
    @State private var imported: Int?

    var body: some View {
        ImportLayout(
            title: .importPasswordsTitle, imported: imported.map { model.strings.plural(.importDone, $0) },
            detail: .importDeleteFile, canImport: preview != nil, save: save
        ) {
            Text(model.strings(.importBody)).foregroundStyle(.secondary)
            Button(model.strings(.importChooseFile)) { choosesFile = true }
                .buttonStyle(StadeFilledButtonStyle(.tonal))
                .accessibilityIdentifier("importFile")
            if let error { ErrorText(text: model.strings(error)) }
            if let preview { summary(preview) }
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            guard case .success(let url) = result else { return }
            preview = ImportFile.text(at: url).flatMap(VaultImport.preview)
            error = preview == nil ? .importUnrecognised : nil
        }
    }

    @ViewBuilder private func summary(_ preview: VaultImportPreview) -> some View {
        StadeSectionLabel(preview.format.rawValue)
        VStack(spacing: 2) {
            ForEach(ItemType.allCases, id: \.self) { type in
                let count = preview.records.count { $0.content.type == type }
                if count > 0 {
                    StadeRow(title: model.strings(type.label), systemImage: type.symbol, position: .middle) {
                        Text(String(count)).monospacedDigit()
                    }
                }
            }
        }
        if preview.skipped > 0 { ErrorText(text: model.strings.plural(.importRowsSkipped, preview.skipped)) }
    }

    private func save() {
        guard let preview else { return }
        Task { imported = await model.perform { try await $0.importRecords(preview) } }
    }
}

private struct ImportLayout<Content: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let title: TextKey
    let imported: String?
    var detail: TextKey?
    let canImport: Bool
    let save: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: 12) {
                    if let imported {
                        StadeEmptyState(systemImage: "checkmark.circle", title: imported, message: detail.map { model.strings($0) } ?? "")
                    } else {
                        content
                    }
                }
                .padding(.top, 12)
            }
            .navigationTitle(model.strings(title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.strings(imported == nil ? .cancel : .close)) { dismiss() }.accessibilityIdentifier("cancel")
                }
                if imported == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(model.strings(.importAction), action: save).disabled(!canImport).accessibilityIdentifier("save")
                    }
                }
            }
        }
    }
}
