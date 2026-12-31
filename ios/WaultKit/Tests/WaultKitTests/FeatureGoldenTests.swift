import Foundation
import StadeUI
import Testing
@testable import WaultKit

@Suite("Behaviour of the Kotlin product")
struct FeatureGoldenTests {
    struct Features: Decodable {
        struct Code: Decodable {
            let secret: String
            let digits: Int
            let period: Int
            let algorithm: String
            let now: Int64
            let code: String
            let remaining: Int
        }

        struct Uri: Decodable {
            let uri: String
            let parsed: GoldenSecret?
        }

        struct Import: Decodable {
            struct Preview: Decodable {
                struct Code: Decodable {
                    let label: String
                    let secret: GoldenSecret

                    private enum Keys: String, CodingKey { case label }

                    init(from decoder: any Decoder) throws {
                        label = try decoder.container(keyedBy: Keys.self).decode(String.self, forKey: .label)
                        secret = try GoldenSecret(from: decoder)
                    }
                }

                let format: String
                let skipped: Int
                let codes: [Code]
            }

            let payload: String
            let preview: Preview?
        }

        struct Strength: Decodable {
            let password: String
            let entropy: Double
            let level: String
            let warnings: [String]
        }

        struct Password: Decodable {
            let length: Int
            let lowercase: Bool
            let uppercase: Bool
            let digits: Bool
            let symbols: Bool
            let excludeAmbiguous: Bool
            let minDigits: Int
            let minSymbols: Int
            let output: String
            let entropy: Double
        }

        struct Phrase: Decodable {
            let words: Int
            let separator: String
            let capitalize: Bool
            let includeNumber: Bool
            let output: String
            let entropy: Double
        }

        struct Search: Decodable {
            let query: String
            let ids: [String]
        }

        struct Match: Decodable {
            let target: String
            let ids: [String]
            let host: String?
            let domain: String?
        }

        struct Health: Decodable {
            let now: Int64
            let score: Int
            let total: Int
            let findings: [String]
            let groups: [String]
        }

        let codes: [Code]
        let uris: [Uri]
        let imports: [Import]
        let strengths: [Strength]
        let generatorSeed: String
        let passwords: [Password]
        let phrases: [Phrase]
        let wordlist: [String]
        let corpusJson: [String]
        let searches: [Search]
        let matches: [Match]
        let health: Health
    }

    struct CorpusItem: Decodable {
        let id: String
        let content: ItemContent
        let folderId: String?
        let favorite: Bool
        let createdAt: Int64
        let updatedAt: Int64
        let revision: Int64
        let updatedBy: String
        let deleted: Bool

        var value: VaultItem {
            VaultItem(
                id: id, content: content, folderId: folderId, favorite: favorite, createdAt: createdAt,
                updatedAt: updatedAt, revision: revision, updatedBy: updatedBy, deleted: deleted
            )
        }
    }

    let golden: Features
    let corpus: [VaultItem]

    init() throws {
        golden = try Golden.load("features", as: Features.self)
        corpus = try golden.corpusJson.map { try JSONDecoder().decode(CorpusItem.self, from: Data($0.utf8)).value }
    }

    @Test func totpCodesMatchIncludingTheRfcVectors() throws {
        #expect(golden.codes.count == 18)
        for vector in golden.codes {
            let secret = TotpSecret(
                secret: vector.secret, digits: vector.digits, periodSeconds: vector.period,
                algorithm: try #require(TotpAlgorithm(rawValue: vector.algorithm.uppercased()))
            )
            let code = try #require(Totp.generate(secret, nowMillis: vector.now))
            #expect(code.code == vector.code)
            #expect(code.secondsRemaining == vector.remaining)
        }
    }

    @Test(arguments: [
        (59, "94287082", "46119246", "90693936"),
        (1_111_111_109, "07081804", "68084774", "25091201"),
        (1_111_111_111, "14050471", "67062674", "99943326"),
        (1_234_567_890, "89005924", "91819424", "93441116"),
        (2_000_000_000, "69279037", "90698825", "38618901"),
        (20_000_000_000, "65353130", "77737706", "47863826")
    ])
    func rfc6238AppendixB(_ seconds: Int64, _ sha1: String, _ sha256: String, _ sha512: String) {
        let seed = "12345678901234567890"
        let cases: [(TotpAlgorithm, Int, String)] = [(.sha1, 20, sha1), (.sha256, 32, sha256), (.sha512, 64, sha512)]
        for (algorithm, length, expected) in cases {
            let key = Data(String(repeating: seed, count: 4).utf8.prefix(length))
            let secret = TotpSecret(secret: Base32.encode(key), digits: 8, algorithm: algorithm)
            #expect(Totp.generate(secret, nowMillis: seconds * 1000)?.code == expected)
        }
    }

    @Test func invalidSecretsGiveNoCode() {
        #expect(Totp.generate(TotpSecret(secret: ""), nowMillis: 0) == nil)
        #expect(Totp.generate(TotpSecret(secret: "01189"), nowMillis: 0) == nil)
    }

    @Test func otpauthLinksParseTheSameWay() {
        for vector in golden.uris { #expect(OtpAuthUri.parse(vector.uri) == vector.parsed?.value) }
    }

    @Test func importsMatch() {
        for vector in golden.imports {
            let preview = TotpImport.preview(vector.payload)
            #expect(preview?.codes.map(\.secret) == vector.preview?.codes.map(\.secret.value))
            #expect(preview?.codes.map(\.label) == vector.preview?.codes.map(\.label))
            #expect(preview?.skipped == vector.preview?.skipped)
        }
    }

    @Test func everyEntryOfABackupIsImported() throws {
        let aegis = """
        {"db":{"entries":[
        {"type":"totp","name":"a","issuer":"One","info":{"secret":"JBSWY3DPEHPK3PXP","algo":"SHA256","digits":8,"period":60}},
        {"type":"hotp","name":"b","issuer":"Two","info":{"secret":"JBSWY3DPEHPK3PXP"}},
        {"type":"totp","name":"c","issuer":"Three","info":{"secret":"JBSWY3DPEHPK3PXP"}}]}}
        """
        let preview = try #require(TotpImport.preview(aegis))
        #expect(preview.codes.map(\.label) == ["One (a)", "Three (c)"])
        #expect(preview.skipped == 1)
        #expect(preview.codes[0].secret.algorithm == .sha256)
        let twoFas = #"{"services":[{"name":"X","secret":"ABCD","otp":{"tokenType":"TOTP"}},{"name":"Y","secret":"ABCD","otp":{"tokenType":"HOTP"}}]}"#
        #expect(TotpImport.preview(twoFas)?.codes.map(\.label) == ["X"])
        #expect(TotpImport.preview(#"{"db":"ciphertext"}"#) == nil)
    }

    @Test func strengthsMatch() {
        for vector in golden.strengths {
            let report = StrengthMeter.evaluate(vector.password)
            #expect(abs(report.entropyBits - vector.entropy) < 1e-9)
            #expect("\(report.level)" == vector.level.lowercased())
            #expect(report.warnings.map(\.rawValue) == vector.warnings)
        }
    }

    @Test func theDefaultPassphraseIsAsStrongAsSixDicewareWords() throws {
        let recipe = PassphraseRecipe()
        #expect(recipe.entropyBits >= 77)
        let phrase = try #require(try PasswordGenerator().passphrase(recipe))
        #expect(phrase.split(separator: "-").count == recipe.words)
    }

    @Test func generatorsDrawTheSameOutput() throws {
        #expect(Wordlist.standard == golden.wordlist)
        let generator = PasswordGenerator(crypto: DeterministicRandom.crypto(golden.generatorSeed))
        for vector in golden.passwords {
            var recipe = PasswordRecipe()
            recipe.length = vector.length
            recipe.lowercase = vector.lowercase
            recipe.uppercase = vector.uppercase
            recipe.digits = vector.digits
            recipe.symbols = vector.symbols
            recipe.excludeAmbiguous = vector.excludeAmbiguous
            recipe.minimumDigits = vector.minDigits
            recipe.minimumSymbols = vector.minSymbols
            #expect(try generator.password(recipe) == vector.output)
            #expect(abs(recipe.entropyBits - vector.entropy) < 1e-9)
        }
        for vector in golden.phrases {
            var recipe = PassphraseRecipe()
            recipe.words = vector.words
            recipe.separator = vector.separator
            recipe.capitalize = vector.capitalize
            recipe.includeNumber = vector.includeNumber
            #expect(try generator.passphrase(recipe) == vector.output)
            #expect(abs(recipe.entropyBits - vector.entropy) < 1e-9)
        }
        var empty = PasswordRecipe()
        (empty.lowercase, empty.uppercase, empty.digits, empty.symbols) = (false, false, false, false)
        #expect(try generator.password(empty) == nil)
    }

    @Test func searchRanksTheSameWay() {
        for vector in golden.searches { #expect(ItemSearch.filter(corpus, query: vector.query).map(\.id) == vector.ids) }
        for vector in golden.matches {
            #expect(ItemSearch.matching(corpus, target: vector.target).map(\.id) == vector.ids)
            #expect(ItemSearch.host(of: vector.target) == vector.host)
            #expect(ItemSearch.host(of: vector.target).map(ItemSearch.registrableDomain) == vector.domain)
        }
    }

    @Test func healthMatches() {
        let report = VaultHealth.analyze(corpus, nowMillis: golden.health.now)
        #expect(report.score == golden.health.score)
        #expect(report.totalLogins == golden.health.total)
        #expect(report.findings.map { "\($0.issue.rawValue)|\($0.itemId)|\($0.title)|\($0.detail)" }.sorted() == golden.health.findings.sorted())
        #expect(report.reuseGroups.map(\.id) == golden.health.groups)
    }
}

@Suite("Bundled resources")
struct ResourceTests {
    @Test(arguments: StadeLanguage.allCases)
    func everyTextExists(_ language: StadeLanguage) {
        let localizer = WaultResources.localizer(language)
        for key in TextKey.allCases {
            #expect(localizer.keys.contains(key.rawValue) || localizer.keys.contains(key.rawValue + ".other"), "\(key.rawValue)")
        }
        let used = Set(TextKey.allCases.map(\.rawValue))
        #expect(localizer.keys.allSatisfy { used.contains(String($0.split(separator: ".")[0])) })
    }

    @Test func pluralsAndArgumentsAreFilledIn() {
        let english = WaultResources.localizer(.english), turkish = WaultResources.localizer(.turkish)
        #expect(english.plural(.itemCount, 1) == "1 item")
        #expect(english.plural(.itemCount, 2) == "2 items")
        #expect(turkish.plural(.itemCount, 1) == "1 kayıt")
        #expect(turkish(.wrongPasswordRemaining, 4) == "Ana parola yanlış — 4 deneme kaldı")
        #expect(turkish(.unlockWith, "Face ID") == "Face ID ile aç")
    }

    @Test func licencesAreComplete() throws {
        let catalog = try WaultResources.licenses()
        #expect(catalog.components.count == 100)
        for component in catalog.components {
            for digest in component.texts { #expect(try !catalog.text(digest).isEmpty) }
        }
        let names = Set(catalog.components.map(\.name))
        #expect(names.isSuperset(of: ["Wault", "Stade Core", "argon2", "ml-kem", "security-framework"]))
    }
}
