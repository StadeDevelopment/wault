package net.wault.item

data class ItemDraft(
    val type: ItemType,
    val title: String,
    val notes: String = "",
    val username: String = "",
    val password: String = "",
    val uris: List<MatchableUri> = emptyList(),
    val cardholderName: String = "",
    val cardNumber: String = "",
    val securityCode: String = "",
    val body: String = "",
    val totpSecret: String = "",
    val totpIssuer: String = ""
) {
    fun applyTo(existing: ItemContent?): ItemContent = when (type) {
        ItemType.Authenticator -> authenticator(existing as? ItemContent.Authenticator)
        ItemType.Login -> (existing as? ItemContent.Login ?: ItemContent.Login(title)).copy(
            title = title,
            username = username,
            password = password,
            uris = uris.filter { it.uri.isNotBlank() },
            notes = notes
        )
        ItemType.Card -> (existing as? ItemContent.Card ?: ItemContent.Card(title)).copy(
            title = title,
            cardholderName = cardholderName,
            number = cardNumber,
            securityCode = securityCode,
            notes = notes
        )
        ItemType.Note -> (existing as? ItemContent.Note ?: ItemContent.Note(title)).copy(title = title, body = body)
        ItemType.Identity -> (existing as? ItemContent.Identity ?: ItemContent.Identity(title)).copy(title = title, notes = notes)
        ItemType.SshKey -> (existing as? ItemContent.SshKey ?: ItemContent.SshKey(title)).copy(title = title, notes = notes)
    }

    private fun authenticator(existing: ItemContent.Authenticator?): ItemContent.Authenticator {
        val entered = TotpSecret(secret = normalizedTotpSecret(), issuer = totpIssuer, account = title)
        if (existing == null) return ItemContent.Authenticator(title = title, secret = entered, notes = notes)
        return existing.copy(
            title = title,
            secret = existing.secret.copy(secret = entered.secret, issuer = entered.issuer),
            notes = notes
        )
    }

    private fun normalizedTotpSecret(): String = totpSecret.filterNot { it == ' ' }.uppercase()
}
