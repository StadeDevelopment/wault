package net.wault.sync

import kotlinx.coroutines.test.runTest
import net.wault.transport.AnnouncingTransport
import net.wault.transport.BaseTransport
import net.wault.transport.Connection
import net.wault.transport.TransportType
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class PairingAnnouncementTest {
    private class RecordingLan : BaseTransport(TransportType.LAN, "Synthetic LAN"), AnnouncingTransport {
        val windows = mutableListOf<Long?>()
        override suspend fun start(handler: suspend (Connection) -> Unit) = Unit
        override suspend fun stop() = Unit
        override suspend fun connect(address: String): Connection? = null
        override fun selfAddress() = "pipe://synthetic-lan"
        override fun openAnnouncementWindow(durationMillis: Long) {
            windows += durationMillis
        }
        override fun closeAnnouncementWindow() {
            windows += null
        }
    }

    private fun scenario(test: suspend (RecordingLan, PairingController) -> Unit) = runTest {
        val host = SyncNode("host", backgroundScope, AtomicLong())
        val lan = RecordingLan()
        try {
            host.vault.setup("synthetic host")
            host.transports.register(lan)
            val controller = PairingController(
                PairingProtocol(host.pairing, host.devices, host.vault),
                host.pairing, host.devices, host.vault, host.transports, host.service
            )
            test(lan, controller)
        } finally {
            host.service.stop()
            host.close()
        }
    }

    @Test
    fun noAnnouncementHappensWithoutPairing() = scenario { lan, _ ->
        assertTrue(lan.windows.isEmpty())
    }

    @Test
    fun hostingOpensABoundedWindowAndCancelClosesIt() = scenario { lan, controller ->
        controller.startHosting()
        assertEquals(PAIRING_ANNOUNCEMENT_WINDOW_MS, lan.windows.first())
        assertTrue(PAIRING_ANNOUNCEMENT_WINDOW_MS in 1..15 * 60_000L)
        controller.cancel()
        assertEquals(null, lan.windows.last())
    }

    @Test
    fun aFailedOfferClosesTheWindow() = scenario { lan, controller ->
        controller.join("not a pairing offer", null)
        assertTrue(lan.windows.isNotEmpty())
        assertEquals(null, lan.windows.last())
    }
}
