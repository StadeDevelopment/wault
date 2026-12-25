package net.wault.item

import kotlin.test.Test
import kotlin.test.assertEquals

class ItemDraftTest {

    private val customFields = listOf(CustomField("synthetic field", "synthetic value", concealed = true))

    @Test
    fun editingALoginKeepsTheFieldsThatAreNotShown() {
        val existing = ItemContent.Login(
            title = "old", username = "old", password = "old", totp = TotpSecret("ABC", "issuer", "account", 8, 60),
            uris = listOf(MatchableUri("https://old.example")), passwordHistory = listOf(PasswordHistoryEntry("older", 5L)),
            passwordChangedAt = 7L, notes = "old", customFields = customFields
        )
        val uris = listOf(MatchableUri("https://new.example", UriMatch.Host))
        val draft = ItemDraft(ItemType.Login, "new", "new notes", username = "u", password = "p", uris = uris + MatchableUri(" "))
        assertEquals(
            existing.copy(title = "new", notes = "new notes", username = "u", password = "p", uris = uris),
            draft.applyTo(existing)
        )
    }

    @Test
    fun editingACardKeepsItsBrandExpiryAndCustomFields() {
        val existing = ItemContent.Card("old", "old", "4000", "synthetic brand", 11, 2031, "999", "old", customFields)
        val draft = ItemDraft(ItemType.Card, "new", "new notes", cardholderName = "holder", cardNumber = "4111", securityCode = "123")
        assertEquals(
            existing.copy(title = "new", notes = "new notes", cardholderName = "holder", number = "4111", securityCode = "123"),
            draft.applyTo(existing)
        )
    }

    @Test
    fun editingAnIdentityKeepsEveryPersonalField() {
        val existing = ItemContent.Identity(
            "old", "first", "last", "person@example.invalid", "phone", "line 1", "line 2", "city", "postal", "country",
            "national", "passport", "old", customFields
        )
        assertEquals(
            existing.copy(title = "new", notes = "new notes"),
            ItemDraft(ItemType.Identity, "new", "new notes").applyTo(existing)
        )
    }

    @Test
    fun editingAnSshKeyKeepsTheKeyMaterial() {
        val existing = ItemContent.SshKey("old", "synthetic private", "synthetic public", "fingerprint", "old", customFields)
        assertEquals(
            existing.copy(title = "new", notes = "new notes"),
            ItemDraft(ItemType.SshKey, "new", "new notes").applyTo(existing)
        )
    }

    @Test
    fun editingANoteKeepsItsCustomFields() {
        val existing = ItemContent.Note("old", "old", customFields)
        assertEquals(existing.copy(title = "new", body = "new body"), ItemDraft(ItemType.Note, "new", body = "new body").applyTo(existing))
    }

    @Test
    fun editingAnAuthenticatorKeepsItsParametersAndCustomFields() {
        val secret = TotpSecret("ABC", "old", "account", 8, 60, TotpAlgorithm.Sha512)
        val existing = ItemContent.Authenticator("old", secret, "old", customFields)
        val draft = ItemDraft(ItemType.Authenticator, "new", "new notes", totpSecret = "ab cd", totpIssuer = "issuer")
        assertEquals(
            existing.copy(title = "new", notes = "new notes", secret = secret.copy(secret = "ABCD", issuer = "issuer")),
            draft.applyTo(existing)
        )
    }

    @Test
    fun aNewItemContainsOnlyWhatWasEntered() {
        assertEquals(ItemContent.Identity("new", notes = "n"), ItemDraft(ItemType.Identity, "new", "n").applyTo(null))
        assertEquals(
            ItemContent.Card("new", "holder", "4111", securityCode = "123", notes = "n"),
            ItemDraft(ItemType.Card, "new", "n", cardholderName = "holder", cardNumber = "4111", securityCode = "123").applyTo(null)
        )
        assertEquals(
            ItemContent.Authenticator("new", TotpSecret("ABCD", "issuer", "new")),
            ItemDraft(ItemType.Authenticator, "new", totpSecret = "ab cd", totpIssuer = "issuer").applyTo(null)
        )
    }
}
