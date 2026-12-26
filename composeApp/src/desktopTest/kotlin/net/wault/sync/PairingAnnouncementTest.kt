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
        var stops = 0
        var connects = 0
        override suspend fun start(handler: suspend (Connection) -> Unit) = Unit
        override suspend fun stop() {
            stops++
        }
        override suspend fun connect(address: String): Connection? {
            connects++
            return null
        }
        override fun selfAddress() = "pipe://synthetic-lan"
        override fun openAnnouncementWindow(durationMillis: Long) {
            windows += durationMillis
        }
        override fun closeAnnouncementWindow() {
            windows += null
        }
    }

    private fun scenario(test: suspend (RecordingLan, PairingController) -> Unit) = hostScenario { _, lan, controller -> test(lan, controller) }

    private fun hostScenario(test: suspend (SyncNode, RecordingLan, PairingController) -> Unit) = runTest {
        val host = SyncNode("host", backgroundScope, AtomicLong())
        val lan = RecordingLan()
        try {
            host.vault.setup("synthetic host")
            host.transports.register(lan)
            val controller = PairingController(
                PairingProtocol(host.pairing, host.devices, host.vault, host.rotation),
                host.pairing, host.devices, host.vault, host.transports, host.service
            )
            test(host, lan, controller)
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

    @Test
    fun turningTheLocalNetworkOffStopsItAndRefusesLanDials() = hostScenario { host, lan, _ ->
        assertTrue(host.service.isTransportEnabled(TransportType.LAN))
        host.service.setTransportEnabled(TransportType.LAN, false)
        assertEquals(1, lan.stops)
        assertEquals(false, host.service.isTransportEnabled(TransportType.LAN))
        assertEquals(null, host.service.dialForPairing("lan://192.0.2.1:7901"))
        assertEquals(0, lan.connects)
        assertTrue(host.service.isTransportEnabled(TransportType.TOR))
        host.service.setTransportEnabled(TransportType.LAN, true)
        assertTrue(host.service.isTransportEnabled(TransportType.LAN))
        host.service.dialForPairing("lan://192.0.2.1:7901")
        assertEquals(1, lan.connects)
    }

    @Test
    fun retryingNearbyDevicesAnnouncesForABoundedTimeWithoutRepairing() = hostScenario { host, lan, _ ->
        host.service.reconnectNearby()
        assertEquals(listOf<Long?>(REDISCOVERY_ANNOUNCEMENT_WINDOW_MS), lan.windows)
        assertTrue(REDISCOVERY_ANNOUNCEMENT_WINDOW_MS > 2 * 60_000L)
        assertTrue(REDISCOVERY_ANNOUNCEMENT_WINDOW_MS <= 10 * 60_000L)
    }

    @Test
    fun retryingWithTheLocalNetworkOffDoesNotAnnounce() = hostScenario { host, lan, _ ->
        host.service.setTransportEnabled(TransportType.LAN, false)
        host.service.reconnectNearby()
        assertTrue(lan.windows.isEmpty())
    }

    @Test
    fun periodicSyncNeverAnnounces() = hostScenario { host, lan, _ ->
        host.service.syncNow()
        assertTrue(lan.windows.isEmpty())
    }
}
