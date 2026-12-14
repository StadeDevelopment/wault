package net.wault.sync

import kotlinx.coroutines.async
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import net.wault.transport.BaseTransport
import net.wault.transport.Connection
import net.wault.transport.TransportType
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class PairingOfferLifetimeTest {
    private val synthetic = object : BaseTransport(TransportType.TOR, "Synthetic") {
        override suspend fun start(handler: suspend (Connection) -> Unit) = Unit
        override suspend fun stop() = Unit
        override suspend fun connect(address: String): Connection? = null
        override fun selfAddress() = "pipe://synthetic"
    }

    private fun scenario(test: suspend TestScope.(SyncNode, PairingController) -> Unit) = runTest {
        val host = SyncNode("host", backgroundScope, AtomicLong())
        try {
            host.vault.setup("synthetic host")
            host.transports.register(synthetic)
            val controller = PairingController(
                PairingProtocol(host.pairing, host.devices, host.vault),
                host.pairing, host.devices, host.vault, host.transports, host.service
            )
            controller.startHosting()
            test(host, controller)
        } finally {
            host.service.stop()
            host.close()
        }
    }

    private suspend fun verifySpent(
        host: SyncNode,
        controller: PairingController,
        previous: String,
        stale: suspend (Connection) -> Unit,
        reason: String
    ) {
        assertEquals(reason, assertIs<PairingState.Error>(controller.state.value).reason)
        assertNull(host.service.pairingAcceptor)
        assertNull(controller.currentPayload())
        assertTrue(host.devices.peers().isEmpty())
        controller.startHosting()
        val replacement = assertNotNull(controller.currentPayload())
        assertFalse(previous == replacement)
        val probe = object : Connection {
            override val remoteAddress = "pipe://probe"
            override suspend fun send(frame: ByteArray) = error("unexpected send")
            override suspend fun receive(): ByteArray? = error("unexpected receive")
            override suspend fun close() = Unit
        }
        stale(probe)
        assertTrue(replacement == controller.currentPayload())
        assertNotNull(host.service.pairingAcceptor)
        controller.cancel()
        assertNull(host.service.pairingAcceptor)
    }

    @Test
    fun failedOfferIsSingleUse() = scenario { host, controller ->
        val previous = assertNotNull(controller.currentPayload())
        val accept = assertNotNull(host.service.pairingAcceptor)
        val (left, right) = connectedPipes()
        right.send(byteArrayOf())
        accept(left)
        verifySpent(host, controller, previous, accept, "Update both devices to Wault pairing v2")
    }

    @Test
    fun timeoutConsumesOfferBeforeAnotherConnectionCanClaimIt() = scenario { host, controller ->
        val previous = assertNotNull(controller.currentPayload())
        val accept = assertNotNull(host.service.pairingAcceptor)
        val pending = async { accept(connectedPipes().first) }
        controller.state.first { it == PairingState.Connecting }
        assertNull(host.service.pairingAcceptor)
        pending.await()
        verifySpent(host, controller, previous, accept, "the other device stopped responding")
    }

    private fun decline(hostAccepts: Boolean) = scenario { host, controller ->
        val previous = assertNotNull(controller.currentPayload())
        val accept = assertNotNull(host.service.pairingAcceptor)
        val guest = SyncNode("guest", backgroundScope, AtomicLong())
        try {
            guest.vault.setup("synthetic guest")
            val offer = assertNotNull(guest.pairing.decodeOffer(previous))
            val response = guest.pairing.createOffer(offer.vaultId, guest.devices.localDevice(), null, null)
            val (left, right) = connectedPipes()
            val pending = async { accept(left) }
            var prompted = false
            val remote = async {
                PairingProtocol(guest.pairing, guest.devices, guest.vault)
                    .join(right, offer, response, "synthetic guest") {
                        prompted = true
                        false
                    }
            }
            controller.state.first { it is PairingState.Confirming || it is PairingState.Error }
            assertTrue(controller.state.value is PairingState.Confirming)
            controller.confirm(hostAccepts)
            pending.await()
            assertEquals(if (hostAccepts) PairingOutcome.Declined else PairingOutcome.PeerDeclined, remote.await())
            assertEquals(hostAccepts, prompted)
            verifySpent(host, controller, previous, accept,
                if (hostAccepts) "the other device declined" else "you declined the pairing")
        } finally {
            guest.close()
        }
    }

    @Test
    fun hostDeclineConsumesOffer() = decline(false)

    @Test
    fun guestDeclineConsumesOffer() = decline(true)

    @Test
    fun lateTimeoutCannotInvalidateReplacement() = scenario { host, controller ->
        val accept = assertNotNull(host.service.pairingAcceptor)
        val old = async { accept(connectedPipes().first) }
        controller.state.first { it == PairingState.Connecting }
        controller.cancel()
        controller.startHosting()
        val current = assertNotNull(controller.currentPayload())
        old.await()
        assertTrue(current == controller.currentPayload())
        assertNotNull(host.service.pairingAcceptor)
    }
}
