package net.wault

import net.wault.security.DEVICE_LABEL_PROPERTY
import net.wault.security.defaultDeviceLabel
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

class TestEnvironmentSwitchesTest {

    private fun properties(vararg pairs: Pair<String, String>): (String) -> String? = mapOf(*pairs)::get

    @Test
    fun `synthetic device label is used without reading the hostname`() {
        var hostnameReads = 0
        val label = defaultDeviceLabel(properties(DEVICE_LABEL_PROPERTY to "Synthetic Mac 01", "user.name" to "synthetic-user")) {
            hostnameReads++
            "real-host"
        }
        assertEquals("Synthetic Mac 01", label)
        assertEquals(0, hostnameReads)
    }

    @Test
    fun `default label behaviour is unchanged without the switch`() {
        assertEquals("synthetic-host", defaultDeviceLabel(properties()) { "synthetic-host" })
        assertEquals("synthetic-user", defaultDeviceLabel(properties("user.name" to "synthetic-user")) { error("no host") })
        assertEquals("Desktop", defaultDeviceLabel(properties()) { null })
    }

    @Test
    fun `invalid synthetic labels fail closed instead of falling back to the hostname`() {
        for (value in listOf("", "   ", " padded", "line\nbreak", "x".repeat(65))) {
            var hostnameReads = 0
            assertFailsWith<IllegalStateException> {
                defaultDeviceLabel(properties(DEVICE_LABEL_PROPERTY to value)) { hostnameReads++; "real-host" }
            }
            assertEquals(0, hostnameReads)
            assertFailsWith<IllegalStateException> { validateTestEnvironmentSwitches(properties(DEVICE_LABEL_PROPERTY to value)) }
        }
    }
}
