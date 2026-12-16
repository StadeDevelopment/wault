package net.wault.sync

import net.wault.transport.BaseTransport
import net.wault.transport.Connection
import net.wault.transport.LinkBoundConnection
import net.wault.transport.TransportType
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.Dispatchers
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.test.runTest
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

private class FakeLanTransport(private val advertised: String) :
    BaseTransport(TransportType.LAN, "Fake LAN") {
    override suspend fun start(handler: suspend (Connection) -> Unit) = Unit
    override suspend fun stop() = Unit
    override suspend fun connect(address: String): Connection? = null
    override fun selfAddress(): String? = advertised
}

@OptIn(ExperimentalCoroutinesApi::class)
class SyncAddressRefreshTest {

    private val time = AtomicLong(1_000L)
    private val opened = mutableListOf<SyncNode>()

    @AfterTest
    fun tearDown() {
        opened.forEach { it.close() }
        opened.clear()
    }

    private fun newNode(label: String, scope: CoroutineScope, advertise: String?, work: CoroutineContext = Dispatchers.IO): SyncNode {
        val node = SyncNode(label, scope, time, work)
        node.vault.setup("master password for $label")
        advertise?.let { node.transports.register(FakeLanTransport(it)) }
        opened.add(node)
        return node
    }

    private fun linkVaults(source: SyncNode, target: SyncNode) {
        val dataKey = source.vault.withDataKey { it.copyOf() }
        target.vault.adoptDataKey(dataKey, "master password for ${target.label}")
    }

    private suspend fun runExchange(
        initiator: SyncNode,
        responder: SyncNode,
        scope: CoroutineScope
    ): Boolean {
        val (initiatorPipe, responderPipe) = connectedPipes()
        return listOf(
            scope.async { initiator.service.exchange(initiatorPipe, responder.deviceId, initiator = true) },
            scope.async { responder.service.exchange(responderPipe, initiator.deviceId, initiator = false) }
        ).awaitAll().all { it }
    }

    @Test
    fun `product sync requires the same LAN binding on both endpoints`() = runTest {
        val alice = newNode("alice", this, "lan://192.0.2.10:7901")
        val bob = newNode("bob", this, "lan://192.0.2.22:7901")
        linkVaults(alice, bob)
        pair(alice, bob)

        fun bound(pipe: Connection, value: Byte): Connection = object : LinkBoundConnection, Connection by pipe {
            override val remoteAddress = "lan://192.0.2.1:7901"
            override suspend fun authenticatedLinkBinding() = ByteArray(32) { value }
        }

        suspend fun exchange(left: Byte, right: Byte): List<Boolean> {
            val (a, b) = connectedPipes()
            return listOf(
                async {
                    try {
                        alice.service.exchange(bound(a, left), bob.deviceId, initiator = true)
                    } finally {
                        a.close()
                    }
                },
                async {
                    try {
                        bob.service.exchange(bound(b, right), alice.deviceId, initiator = false)
                    } finally {
                        b.close()
                    }
                }
            ).awaitAll()
        }

        assertEquals(listOf(false, false), exchange(1, 2))
        assertNull(alice.devices.peer(bob.deviceId)?.lanAddress)
        assertNull(bob.devices.peer(alice.deviceId)?.lanAddress)
        assertEquals(listOf(true, true), exchange(3, 3))
        assertEquals("lan://192.0.2.22:7901", alice.devices.peer(bob.deviceId)?.lanAddress)
    }

    @Test
    fun `peers learn each other's current address from a sync`() = runTest {
        val alice = newNode("alice", this, "lan://192.168.1.10:7901")
        val bob = newNode("bob", this, "lan://192.168.1.22:7901")
        linkVaults(alice, bob)
        pair(alice, bob)

        assertNull(
            alice.devices.peer(bob.deviceId)?.lanAddress,
            "pairing in this harness starts with no address, which is what goes stale in the field"
        )

        assertTrue(runExchange(alice, bob, this))

        assertEquals(
            "lan://192.168.1.22:7901",
            alice.devices.peer(bob.deviceId)?.lanAddress,
            "alice must record where bob can now be reached"
        )
        assertEquals(
            "lan://192.168.1.10:7901",
            bob.devices.peer(alice.deviceId)?.lanAddress,
            "the responder must learn the initiator's address too"
        )
    }

    @Test
    fun `claimed peer receives no addresses and cannot hold the legitimate exchange lock`() = runTest {
        val alice = newNode("alice", this, "lan://192.0.2.10:7901")
        val bob = newNode("bob", this, "lan://192.0.2.22:7901")
        linkVaults(alice, bob)
        pair(alice, bob)

        val (responder, attacker) = connectedPipes()
        val awaiting = async {
            try {
                bob.service.exchange(responder, alice.deviceId, initiator = false)
            } finally {
                responder.close()
            }
        }
        val id = alice.deviceId.encodeToByteArray()
        val key = alice.crypto.generateAgreementKeyPair()
        val first = "WAULT-SYNC/2".encodeToByteArray() + byteArrayOf(id.size.toByte()) + id + key.publicKey
        attacker.send(first)
        val challenge = assertNotNull(attacker.receive())
        assertEquals(64, challenge.size)
        assertTrue(runExchange(alice, bob, this))
        attacker.send(ByteArray(64))
        assertFalse(awaiting.await())
        assertNull(attacker.receive())
    }

    @Test
    fun `captured peer proof fails on a fresh responder challenge`() = runTest {
        val alice = newNode("alice", this, null)
        val bob = newNode("bob", this, "lan://192.0.2.22:7901")
        linkVaults(alice, bob)
        pair(alice, bob)

        val (sender, receiver) = connectedPipes()
        val captured = mutableListOf<ByteArray>()
        val recording = object : Connection by sender {
            override suspend fun send(frame: ByteArray) {
                captured.add(frame.copyOf())
                sender.send(frame)
            }
        }
        assertTrue(listOf(
            async { alice.service.exchange(recording, bob.deviceId, initiator = true) },
            async { bob.service.exchange(receiver, alice.deviceId, initiator = false) }
        ).awaitAll().all { it })

        val (responder, replay) = connectedPipes()
        val awaiting = async {
            try {
                bob.service.exchange(responder, alice.deviceId, initiator = false)
            } finally {
                responder.close()
            }
        }
        replay.send(captured[0])
        assertEquals(64, assertNotNull(replay.receive()).size)
        replay.send(captured[1])
        assertFalse(awaiting.await())
        assertNull(replay.receive())
    }

    @Test
    fun `a changed address overwrites the stale one`() = runTest {
        val alice = newNode("alice", this, "lan://192.168.1.10:7901")
        val bob = newNode("bob", this, "lan://192.168.1.22:7901")
        linkVaults(alice, bob)
        pair(alice, bob)

        assertTrue(runExchange(alice, bob, this))
        assertEquals("lan://192.168.1.22:7901", alice.devices.peer(bob.deviceId)?.lanAddress)

        bob.transports.register(FakeLanTransport("lan://10.0.0.5:7901"))
        assertTrue(runExchange(alice, bob, this))

        assertEquals(
            "lan://10.0.0.5:7901",
            alice.devices.peer(bob.deviceId)?.lanAddress,
            "after bob moves networks alice must follow him, not keep dialling the old IP"
        )
    }

    @Test
    fun `a peer with no address is reported instead of failing silently`() = runTest {
        val onScheduler = StandardTestDispatcher(testScheduler)
        val alice = newNode("alice", this, null, onScheduler)
        val bob = newNode("bob", this, null, onScheduler)
        linkVaults(alice, bob)
        pair(alice, bob)

        alice.service.syncNow()
        testScheduler.advanceUntilIdle()

        assertEquals(
            SyncOutcome.NoKnownAddress,
            alice.service.statusOf(bob.deviceId).outcome,
            "a peer we have no address for must surface a reason, not silently do nothing"
        )
    }

    @Test
    fun `a successful exchange is reported as healthy`() = runTest {
        val alice = newNode("alice", this, "lan://192.168.1.10:7901")
        val bob = newNode("bob", this, "lan://192.168.1.22:7901")
        linkVaults(alice, bob)
        pair(alice, bob)

        assertTrue(runExchange(alice, bob, this))

        assertTrue(
            bob.service.statusOf(alice.deviceId).isHealthy,
            "an inbound sync that completed must show as succeeded"
        )
        assertTrue(bob.service.statusOf(alice.deviceId).hasSynced)
    }
}
