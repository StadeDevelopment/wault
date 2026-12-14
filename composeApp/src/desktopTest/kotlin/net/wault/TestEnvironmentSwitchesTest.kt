package net.wault

import net.wault.security.DEVICE_LABEL_PROPERTY
import net.wault.security.defaultDeviceLabel
import net.wault.transport.Connection
import net.wault.transport.TransportInfo
import net.wault.transport.TransportPlugin
import net.wault.transport.TransportType
import net.wault.transport.desktopTransportPlugins
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

private class InertTransport(override val type: TransportType) : TransportPlugin {
    override val info: StateFlow<TransportInfo> = MutableStateFlow(TransportInfo(type, type.name, available = false, running = false))
    override suspend fun start(handler: suspend (Connection) -> Unit) = Unit
    override suspend fun stop() = Unit
    override suspend fun connect(address: String): Connection? = null
    override fun selfAddress(): String? = null
}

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

    @Test
    fun `LAN switch accepts only exact values`() {
        assertFalse(lanTransportDisabled(properties()))
        assertTrue(lanTransportDisabled(properties(LAN_TRANSPORT_PROPERTY to "disabled")))
        assertFalse(lanTransportDisabled(properties(LAN_TRANSPORT_PROPERTY to "enabled")))
        for (value in listOf("false", "off", "Disabled", "")) {
            assertFailsWith<IllegalStateException> { validateTestEnvironmentSwitches(properties(LAN_TRANSPORT_PROPERTY to value)) }
        }
    }

    @Test
    fun `disabled LAN never constructs the LAN transport`() {
        var lanConstructed = 0
        val plugins = desktopTransportPlugins(
            lanDisabled = true,
            lanTransport = { lanConstructed++; InertTransport(TransportType.LAN) },
            torTransport = { InertTransport(TransportType.TOR) }
        )
        assertEquals(0, lanConstructed)
        assertEquals(listOf(TransportType.TOR), plugins.map { it.type })
        assertEquals(
            listOf(TransportType.LAN, TransportType.TOR),
            desktopTransportPlugins(false, { InertTransport(TransportType.LAN) }, { InertTransport(TransportType.TOR) }).map { it.type }
        )
    }
}
