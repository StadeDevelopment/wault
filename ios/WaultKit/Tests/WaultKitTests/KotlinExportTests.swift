import Foundation
import Testing
@testable import WaultKit

private let exportRoot = ProcessInfo.processInfo.environment["WAULT_EXPORT_DIR"]

@Suite("Vaults for the Kotlin verifier", .enabled(if: exportRoot != nil))
struct KotlinExportTests {
    struct Codec: Decodable {
        struct Record: Decodable { let plaintext: String }
        let records: [Record]
    }

    @Test(arguments: [false, true])
    func writeAVault(_ rotated: Bool) async throws {
        let golden = try GoldenVaults.load()
        let root = URL(fileURLWithPath: try #require(exportRoot))
        let directory = root.appendingPathComponent(rotated ? "rotated" : "plain")
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = try VaultSession(directory: directory, deviceLabel: "iPhone")
        let setup = try await session.create(golden.master)
        let folder = try #require(try await session.apply(.create(name: "İş", icon: "work")))
        var expected = [String]()
        for record in try Golden.load("codec", as: Codec.self).records {
            let body = try JSONDecoder().decode(ItemBody.self, from: Data(record.plaintext.utf8))
            let item = try await session.createItem(body.content, folderId: folder.id, favorite: body.favorite)
            expected.append(item.id + "\t" + String(decoding: ItemBody(content: item.content, folderId: folder.id, favorite: item.favorite).json.encoded, as: UTF8.self))
        }
        if rotated { #expect(try await session.rotateDataKey()) }
        try await session.close()
        try expected.joined(separator: "\n").write(to: directory.appendingPathComponent("items.tsv"), atomically: true, encoding: .utf8)
        try [setup.vaultId, setup.recoveryKey, folder.id].joined(separator: "\n")
            .write(to: directory.appendingPathComponent("facts.txt"), atomically: true, encoding: .utf8)
    }

    @Test func writeAVaultResetAfterRecovery() async throws {
        let root = URL(fileURLWithPath: try #require(exportRoot))
        let directory = root.appendingPathComponent("recovered")
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = try VaultSession(directory: directory, deviceLabel: "iPhone")
        let setup = try await session.create("synthetic first password")
        try await session.createItem(.note(NoteContent(title: "kept")))
        await session.lock()
        #expect(try await session.unlockWithRecoveryKey(setup.recoveryKey) == .success)
        #expect(try await session.resetMasterPassword("synthetic second password") == .changed)
        #expect(try await session.setDuressPassword("synthetic duress password") == .saved)
        try await session.close()
        try setup.recoveryKey.write(to: directory.appendingPathComponent("facts.txt"), atomically: true, encoding: .utf8)
    }
}
