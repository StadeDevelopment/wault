package net.wault.sync

import kotlinx.coroutines.CompletableDeferred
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
                PairingProtocol(host.pairing, host.devices, host.vault, host.rotation),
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

    private suspend fun TestScope.withGuest(test: suspend (SyncNode) -> Unit) {
        val guest = SyncNode("guest", backgroundScope, AtomicLong())
        try {
            guest.vault.setup("synthetic guest")
            test(guest)
        } finally {
            guest.close()
        }
    }

    private fun assertOfferStillOpen(host: SyncNode, controller: PairingController, previous: String) {
        assertEquals(previous, controller.currentPayload())
        assertNotNull(host.service.pairingAcceptor)
        assertTrue(host.devices.peers().isEmpty())
    }

    private suspend fun knock(accept: suspend (Connection) -> Unit, metadata: ByteArray?) {
        val (left, right) = connectedPipes()
        if (metadata != null) right.send(metadata)
        accept(left)
    }

    @Test
    fun malformedFirstMessageLeavesTheOfferOpen() = scenario { host, controller ->
        val previous = assertNotNull(controller.currentPayload())
        val accept = assertNotNull(host.service.pairingAcceptor)
        knock(accept, byteArrayOf())
        assertOfferStillOpen(host, controller, previous)
    }

    @Test
    fun silentConnectionTimesOutWithoutConsumingTheOffer() = scenario { host, controller ->
        val previous = assertNotNull(controller.currentPayload())
        val accept = assertNotNull(host.service.pairingAcceptor)
        knock(accept, null)
        assertOfferStillOpen(host, controller, previous)
    }

    @Test
    fun wrongVaultLeavesTheOfferOpen() = scenario { host, controller ->
        val previous = assertNotNull(controller.currentPayload())
        val accept = assertNotNull(host.service.pairingAcceptor)
        withGuest { guest ->
            val foreign = guest.pairing.createOffer(assertNotNull(guest.vault.vaultId()), guest.devices.localDevice(), null, null)
            knock(accept, guest.pairing.encodeMetadata(foreign))
        }
        assertOfferStillOpen(host, controller, previous)
    }

    @Test
    fun ineligibleDeviceLeavesTheOfferOpen() = scenario { host, controller ->
        val previous = assertNotNull(controller.currentPayload())
        val accept = assertNotNull(host.service.pairingAcceptor)
        val offer = assertNotNull(host.pairing.decodeOffer(previous))
        withGuest { guest ->
            val impostor = guest.pairing.createOffer(offer.vaultId, guest.devices.localDevice(), null, null).copy(deviceId = offer.deviceId)
            knock(accept, guest.pairing.encodeMetadata(impostor))
        }
        assertOfferStillOpen(host, controller, previous)
    }

    @Test
    fun onlyOneOfTwoEligibleConnectionsClaimsTheOffer() = scenario { host, controller ->
        val previous = assertNotNull(controller.currentPayload())
        val accept = assertNotNull(host.service.pairingAcceptor)
        val offer = assertNotNull(host.pairing.decodeOffer(previous))
        withGuest { first ->
            withGuest { second ->
                val pipes = listOf(first, second).map { guest ->
                    val (left, right) = connectedPipes()
                    right.send(guest.pairing.encodeMetadata(guest.pairing.createOffer(offer.vaultId, guest.devices.localDevice(), null, null)))
                    left
                }
                val attempts = pipes.map { pipe -> async { accept(pipe) } }
                controller.state.first { it == PairingState.Connecting }
                assertNull(host.service.pairingAcceptor)
                attempts.forEach { it.await() }
                assertEquals("the other device stopped responding", assertIs<PairingState.Error>(controller.state.value).reason)
                assertNull(controller.currentPayload())
                assertTrue(host.devices.peers().isEmpty())
            }
        }
    }

    @Test
    fun claimedTimeoutConsumesTheOffer() = scenario { host, controller ->
        val previous = assertNotNull(controller.currentPayload())
        val accept = assertNotNull(host.service.pairingAcceptor)
        val offer = assertNotNull(host.pairing.decodeOffer(previous))
        withGuest { guest ->
            val pending = async {
                knock(accept, guest.pairing.encodeMetadata(guest.pairing.createOffer(offer.vaultId, guest.devices.localDevice(), null, null)))
            }
            controller.state.first { it == PairingState.Connecting }
            assertNull(host.service.pairingAcceptor)
            pending.await()
        }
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
            val shown = CompletableDeferred<String>()
            val hostSubmitted = CompletableDeferred<Unit>()
            val remote = async {
                PairingProtocol(guest.pairing, guest.devices, guest.vault, guest.rotation)
                    .join(right, offer, response, "synthetic guest") { code ->
                        shown.complete(code)
                        hostSubmitted.await()
                        false
                    }
            }
            controller.state.first { it is PairingState.EnteringCode || it is PairingState.Error }
            assertTrue(controller.state.value is PairingState.EnteringCode)
            controller.submitCode(if (hostAccepts) shown.await() else null)
            if (hostAccepts) hostSubmitted.complete(Unit)
            pending.await()
            assertEquals(if (hostAccepts) PairingOutcome.Declined else PairingOutcome.PeerDeclined, remote.await())
            assertTrue(shown.isCompleted)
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
        val offer = assertNotNull(host.pairing.decodeOffer(assertNotNull(controller.currentPayload())))
        withGuest { guest ->
            val old = async {
                knock(accept, guest.pairing.encodeMetadata(guest.pairing.createOffer(offer.vaultId, guest.devices.localDevice(), null, null)))
            }
            controller.state.first { it == PairingState.Connecting }
            controller.cancel()
            controller.startHosting()
            val current = assertNotNull(controller.currentPayload())
            old.await()
            assertTrue(current == controller.currentPayload())
            assertNotNull(host.service.pairingAcceptor)
        }
    }

    @Test
    fun aConnectionAdmittedAfterCancelCannotClaimTheReplacement() = scenario { host, controller ->
        val accept = assertNotNull(host.service.pairingAcceptor)
        val offer = assertNotNull(host.pairing.decodeOffer(assertNotNull(controller.currentPayload())))
        controller.cancel()
        controller.startHosting()
        val current = assertNotNull(controller.currentPayload())
        withGuest { guest ->
            knock(accept, guest.pairing.encodeMetadata(guest.pairing.createOffer(offer.vaultId, guest.devices.localDevice(), null, null)))
        }
        assertEquals(current, controller.currentPayload())
        assertNotNull(host.service.pairingAcceptor)
    }
}
