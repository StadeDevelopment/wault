package net.wault.ui

import net.wault.ui.i18n.AppLocale
import net.wault.ui.i18n.localeToStrings
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

class VaultUnavailableMessageTest {

    @Test
    fun `every supported language explains that the vault directory could not be opened`() {
        val messages = AppLocale.entries.associateWith { localeToStrings(it).vaultDirectoryUnavailable }
        messages.values.forEach { assertTrue(it.isNotBlank()) }
        assertEquals("Wault could not open its vault directory.", messages.getValue(AppLocale.English))
        assertEquals("Wault kasa dizinini açamadı.", messages.getValue(AppLocale.Turkish))
        assertNotEquals(messages.getValue(AppLocale.English), messages.getValue(AppLocale.Turkish))
    }

    @Test
    fun `the desktop fallback screen does not hard code its text`() {
        val main = File("src/desktopMain/kotlin/net/wault/Main.kt").readText()
        assertFalse(main.contains("Text(\"Wault could not open its vault directory.\")"))
        assertTrue(main.contains("vaultDirectoryUnavailable"))
    }
}
