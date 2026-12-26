import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import WaultKit

@Suite("Importing from other managers")
struct ImportTests {
    struct Vector: Decodable {
        struct Item: Decodable {
            let folder: String?
            let body: String
        }

        let text: String
        let rows: [[String]]
        let format: String?
        let skipped: Int?
        let folders: [String]?
        let items: [Item]?
    }

    @Test func csvExportsMatchTheKotlinImporter() throws {
        let vectors = try Golden.load("csv", as: [Vector].self)
        #expect(vectors.count == 13)
        for vector in vectors {
            #expect(Csv.parse(vector.text) == vector.rows)
            let preview = VaultImport.preview(vector.text)
            #expect(preview?.format.rawValue == vector.format)
            #expect(preview?.skipped == vector.skipped)
            #expect(preview?.folderNames == vector.folders)
            #expect(preview?.records.map(\.folderName) == vector.items?.map(\.folder))
            let bodies = preview?.records.map { record in
                String(decoding: ItemBody(content: record.content, favorite: record.favorite).json.encoded, as: UTF8.self)
            }
            #expect(bodies == vector.items?.map(\.body))
        }
    }

    @Test func columnsThatKotlinDropsAreKept() throws {
        let bitwarden = "folder,favorite,type,name,notes,fields,login_uri,login_username,login_password,login_totp\n"
            + ",,login,Site,,\"PIN: 12: 34\nBoş\",\"https://a.example\r\nhttps://b.example\",u,p,\n"
        guard case .login(let login) = try #require(VaultImport.preview(bitwarden)).records[0].content else { Issue.record("type"); return }
        #expect(login.customFields == [CustomField(name: "PIN", value: "12: 34"), CustomField(name: "Boş", value: "")])
        #expect(login.uris.map(\.uri) == ["https://a.example", "https://b.example"])
        let keepass = "Group,Title,Username,Password,URL,Notes,TOTP\n,Site,u,p,,,otpauth://totp/S:u?secret=GEZDGNBVGY3TQOJQ&algorithm=SHA512\n"
        guard case .login(let entry) = try #require(VaultImport.preview(keepass)).records[0].content else { Issue.record("type"); return }
        #expect(entry.totp?.algorithm == .sha512)
    }

    @Test func bitwardenCustomFieldsAreKeptOnEveryKindOfRecord() throws {
        let text = "folder,favorite,type,name,notes,fields\n,,login,A,,Kod: 1\n,,note,B,,Kod: 1\n,,card,C,,Kod: 1\n,,identity,D,,Kod: 1\n"
        let records = try #require(VaultImport.preview(text)).records
        #expect(records.map { record in
            switch record.content {
            case .login(let content): content.customFields
            case .note(let content): content.customFields
            case .card(let content): content.customFields
            case .identity(let content): content.customFields
            default: []
            }
        } == Array(repeating: [CustomField(name: "Kod", value: "1")], count: 4))
    }

    @Test func importedRecordsLandInTheirFolders() async throws {
        let session = try VaultSession(directory: temporaryDirectory(), parameters: fastParameters, deviceLabel: "Test")
        _ = try await session.create("synthetic master password")
        let existing = try #require(try await session.apply(.create(name: "BANKA", icon: "bank")))
        let text = "url,username,password,totp,extra,name,grouping,fav\nhttps://a.example,u,p,,,A,Banka,0\nhttps://b.example,u,p,,,B,Yeni,0\nhttps://c.example,u,p,,,C,yeni,0\nhttps://d.example,u,p,,,D,,0\n"
        #expect(try await session.importRecords(#require(VaultImport.preview(text))) == 4)
        let snapshot = await session.snapshot()
        #expect(snapshot.folders.count == 2)
        let created = try #require(snapshot.folders.first { $0.id != existing.id })
        #expect(snapshot.items.map(\.folderId) == [existing.id, created.id, created.id, nil])
        await session.lock()
        await #expect(throws: VaultFailure.locked) { try await session.importRecords(#require(VaultImport.preview(text))) }
    }

    @Test func everyBackupEntryIsImportedOrReported() throws {
        let entries = """
        {"type":"totp","name":"a","issuer":"One","info":{"secret":"JBSWY3DPEHPK3PXP","algo":"SHA256","digits":8,"period":60}},
        {"type":"totp","name":"b","issuer":"Two","info":{"secret":"JBSWY3DPEHPK3PXP"}},
        {"type":"steam","name":"c","issuer":"Steam","info":{"secret":"JBSWY3DPEHPK3PXP"}},
        {"type":"hotp","name":"d","issuer":"Four","info":{"secret":"JBSWY3DPEHPK3PXP","counter":3}},
        {"type":"totp","name":"e","issuer":"Five","info":{"secret":""}}
        """
        let aegis = try #require(TotpImport.preview("{\"version\":1,\"db\":{\"version\":2,\"entries\":[\(entries)]}}"))
        #expect(aegis.format == .aegis)
        #expect(aegis.codes.map(\.label) == ["One (a)", "Two (b)"])
        #expect(aegis.skipped == 3)
        #expect(aegis.codes[0].secret.algorithm == .sha256)
        #expect(aegis.codes[0].secret.digits == 8)
        #expect(aegis.codes[0].secret.periodSeconds == 60)
        #expect(aegis.codes[1].secret.algorithm == .sha1)
        let twoFas = try #require(TotpImport.preview("""
        {"schemaVersion":4,"services":[
        {"name":"Bir","secret":"JBSWY3DPEHPK3PXP","otp":{"account":"x","issuer":"Bir","algorithm":"SHA512","digits":6,"period":30,"tokenType":"TOTP"}},
        {"name":"İki","secret":"JBSWY3DPEHPK3PXP","otp":{"account":"y","tokenType":"HOTP","counter":1}},
        {"name":"Üç","secret":"JBSWY3DPEHPK3PXP","otp":{"account":"z","tokenType":"TOTP"}}]}
        """))
        #expect(twoFas.format == .twoFas)
        #expect(twoFas.codes.count == 2)
        #expect(twoFas.skipped == 1)
        #expect(twoFas.codes[0].secret.algorithm == .sha512)
    }

    @Test func encryptedBackupsAreNamedAsSuch() {
        #expect(TotpImport.isEncryptedBackup(#"{"version":1,"header":{},"db":"AAAA"}"#))
        #expect(TotpImport.isEncryptedBackup(#"{"services":[],"servicesEncrypted":"a:b:c"}"#))
        #expect(!TotpImport.isEncryptedBackup(#"{"db":{"entries":[]}}"#))
        #expect(!TotpImport.isEncryptedBackup("text"))
        #expect(TotpImport.preview(#"{"services":[],"servicesEncrypted":"a:b:c"}"#) == nil)
    }

    @Test func qrImagesRoundTrip() throws {
        let link = "otpauth://totp/%C3%96rnek:a?secret=JBSWY3DPEHPK3PXP&algorithm=SHA256"
        for text in [link, "wault://pair-v2?d=" + String(repeating: "Ab3_-", count: 260)] {
            let image = try #require(QrImage.encode(text))
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            #expect(QrImage.payloads(in: data as Data) == [text])
        }
        #expect(QrImage.payloads(in: Data("not an image".utf8)).isEmpty)
        #expect(QrImage.encode(String(repeating: "x", count: 4000)) == nil)
    }
}
