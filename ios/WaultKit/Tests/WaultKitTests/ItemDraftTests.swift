import Foundation
import Testing
@testable import WaultKit

@Suite("Editing items")
struct ItemDraftTests {
    static let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    static let field = CustomField(name: "PUK", value: "synthetic", concealed: true)

    private func item(_ content: ItemContent) -> VaultItem {
        VaultItem(id: "one", content: content, folderId: "folder", favorite: true, createdAt: 1, updatedAt: 2, revision: 3, updatedBy: "device")
    }

    @Test func openingAndSavingWithoutAChangeKeepsEveryField() {
        var login = LoginContent(title: "Login")
        login.username = "user"
        login.password = "secret"
        login.totp = TotpSecret(secret: Self.secret, issuer: "Issuer", account: "a", digits: 8, periodSeconds: 60, algorithm: .sha256)
        login.uris = [MatchableUri(uri: "https://example.com", match: .exact)]
        login.passwordHistory = [PasswordHistoryEntry(password: "old", replacedAt: 5)]
        login.passwordChangedAt = 5
        login.customFields = [Self.field]
        var card = CardContent(title: "Card")
        card.brand = "Visa"
        card.expiryMonth = 4
        card.expiryYear = 2020
        card.customFields = [Self.field]
        var identity = IdentityContent(title: "Identity")
        identity.nationalId = "synthetic"
        identity.addressLine2 = "Floor 2"
        identity.customFields = [Self.field]
        var ssh = SshKeyContent(title: "Key")
        ssh.fingerprint = "SHA256:synthetic"
        ssh.customFields = [Self.field]
        var note = NoteContent(title: "Note")
        note.customFields = [Self.field]
        var code = AuthenticatorContent(title: "Code", secret: TotpSecret(secret: Self.secret, issuer: "I", digits: 7, algorithm: .sha512))
        code.customFields = [Self.field]
        let contents: [ItemContent] = [.login(login), .card(card), .identity(identity), .sshKey(ssh), .note(note), .authenticator(code)]
        for content in contents {
            let draft = ItemDraft(item(content))
            #expect(draft.isValid)
            #expect(draft.content == content)
            #expect(draft.folderId == "folder")
        }
        #expect(ItemDraft(item(.card(card))).years.contains(2020))
    }

    @Test func customFieldsCanBeAddedChangedAndRemovedOnEveryType() {
        for type in ItemType.allCases {
            var draft = ItemDraft(type: type)
            draft.title = "Title"
            draft.totpText = type == .authenticator ? Self.secret : ""
            draft.customFields = [CustomFieldRow(), CustomFieldRow(), CustomFieldRow()]
            draft.customFields[0].field = Self.field
            draft.customFields[2].field.name = "Empty value"
            let created = draft.content
            #expect(created.customFields == [Self.field, CustomField(name: "Empty value", value: "")])
            var edited = ItemDraft(item(created))
            edited.customFields[0].field.value = "changed"
            edited.customFields[1].field.name = ""
            #expect(edited.content.customFields == [
                CustomField(name: "PUK", value: "changed", concealed: true), CustomField(name: "", value: "")
            ])
            edited.customFields.removeAll()
            #expect(edited.content.customFields.isEmpty)
        }
    }

    @Test func codeFieldAcceptsALinkOrAKeyAndRefusesTheRest() {
        var draft = ItemDraft(type: .authenticator)
        draft.title = "GitHub"
        #expect(!draft.isValid)
        draft.totpText = "not a key!"
        #expect(!draft.isValid)
        draft.totpText = " gezd gnbv gy3t qojq gezd gnbv gy3t qojq "
        guard case .authenticator(let typed) = draft.content else { Issue.record("wrong type"); return }
        #expect(draft.isValid)
        #expect(typed.secret == TotpSecret(secret: Self.secret, issuer: "GitHub"))
        draft.totpText = "otpauth://totp/Mail:me?secret=\(Self.secret)&digits=8&period=60&algorithm=SHA256"
        guard case .authenticator(let linked) = draft.content else { Issue.record("wrong type"); return }
        #expect(linked.secret == TotpSecret(secret: Self.secret, issuer: "Mail", account: "me", digits: 8, periodSeconds: 60, algorithm: .sha256))
    }

    @Test func blankRowsAreDroppedAndBrokenPatternsAreRefused() {
        var draft = ItemDraft(type: .login)
        #expect(!draft.isValid)
        draft.title = "Site"
        #expect(draft.isValid)
        guard case .login(let empty) = draft.content else { Issue.record("wrong type"); return }
        #expect(empty.uris.isEmpty && empty.totp == nil)
        draft.uris = [UriRow(uri: MatchableUri(uri: "([", match: .regex))]
        #expect(!draft.isValid)
    }
}

@Suite("AutoFill matching")
struct LoginMatcherTests {
    private func login(_ title: String, _ uri: String, match: UriMatch = .domain, password: String = "p") -> VaultItem {
        VaultItem(
            id: title, content: .login(LoginContent(title: title, password: password, uris: [MatchableUri(uri: uri, match: match)])),
            folderId: nil, favorite: false, createdAt: 0, updatedAt: 0, revision: 1, updatedBy: ""
        )
    }

    @Test func domainsAndUrlsFollowTheMatchRules() {
        let items = [
            login("sub", "https://login.example.com"), login("host", "https://a.example.com", match: .host),
            login("never", "https://example.com", match: .never), login("empty", "https://example.com", password: ""),
            login("lookalike", "https://example.com.attacker.test")
        ]
        #expect(LoginMatcher.matches(items, services: ["example.com"]).map(\.id) == ["sub"])
        #expect(Set(LoginMatcher.matches(items, services: ["https://a.example.com/x", "example.com"]).map(\.id)) == ["sub", "host"])
        #expect(LoginMatcher.matches(items, services: ["", "attacker.test"]).map(\.id) == ["lookalike"])
        #expect(LoginMatcher.displayName("https://a.example.com/x") == "a.example.com")
    }
}
