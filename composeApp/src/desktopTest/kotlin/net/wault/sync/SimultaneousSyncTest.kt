package net.wault.sync

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import net.wault.item.ItemContent
import net.wault.transport.BaseTransport
import net.wault.transport.Connection
import net.wault.transport.TransportType
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

private const val TURN_FRAME = 3

private class Crossing(private val refused: String? = null) {
    private val held = mutableMapOf<String, CrossingConnection>()

    suspend fun arrive(connection: CrossingConnection) {
        held[connection.side] = connection
        if (held.size < 2) return
        val both = held.values.toList()
        held.clear()
        both.filter { it.side != refused }.forEach { it.deliver() }
        both.filter { it.side == refused }.forEach { it.close() }
    }
}

private class CrossingConnection(
    private val inner: Connection,
    val side: String,
    private val crossing: Crossing
) : Connection by inner {
    private val held = mutableListOf<ByteArray>()
    private var count = 0
    private var delivers = true

    override suspend fun send(frame: ByteArray) {
        val index = count++
        if (index == TURN_FRAME - 1) delivers = false
        if (delivers) return inner.send(frame)
        held.add(frame)
        if (index == TURN_FRAME) crossing.arrive(this)
    }

    suspend fun deliver() {
        delivers = true
        held.forEach { inner.send(it) }
        held.clear()
    }
}

private class CrossingTransport(
    private val side: String,
    private val network: MutableMap<String, suspend (Connection) -> Unit>,
    private val crossing: Crossing,
    private val scope: CoroutineScope
) : BaseTransport(TransportType.TOR, "Memory") {
    var dials = 0

    override suspend fun start(handler: suspend (Connection) -> Unit) {
        network["tor://$side"] = handler
    }

    override suspend fun stop() {
        network.remove("tor://$side")
    }

    override suspend fun connect(address: String): Connection? {
        val handler = network[address] ?: return null
        dials++
        val (near, far) = connectedPipes()
        scope.launch { handler(far) }
        return CrossingConnection(near, side, crossing)
    }

    override fun selfAddress(): String = "tor://$side"
}

@OptIn(ExperimentalCoroutinesApi::class)
class SimultaneousSyncTest {
    private val time = AtomicLong(1_000L)
    private val opened = mutableListOf<SyncNode>()

    @AfterTest
    fun tearDown() = opened.forEach { it.close() }

    private fun TestScope.pairedNodes(): Pair<SyncNode, SyncNode> {
        val nodes = listOf("alice", "bob").map { label ->
            SyncNode(label, backgroundScope, time, StandardTestDispatcher(testScheduler)).also {
                it.vault.setup("synthetic $label")
                opened.add(it)
            }
        }
        val (alice, bob) = nodes
        bob.vault.adoptDataKey(alice.vault.withDataKey { it.copyOf() }, "synthetic bob")
        pair(alice, bob)
        nodes.forEach {
            it.items.load()
            it.items.create(ItemContent.Note(title = "From ${it.label}"))
        }
        return alice to bob
    }

    private fun titles(node: SyncNode) = node.items.items.value.map { it.title }.sorted()

    private suspend fun dial(node: SyncNode, peer: SyncNode, connection: Connection): Boolean = try {
        node.service.exchange(connection, peer.deviceId, true)
    } finally {
        connection.close()
    }

    private suspend fun serve(node: SyncNode, connection: Connection): Boolean =
        node.service.exchange(connection, null, false)

    private fun crossed(refused: String?) = runTest {
        val (alice, bob) = pairedNodes()
        val crossing = Crossing(refused)
        val one = connectedPipes()
        val two = connectedPipes()
        val dialled = listOf(
            async { dial(alice, bob, CrossingConnection(one.first, "alice", crossing)) },
            async { dial(bob, alice, CrossingConnection(two.first, "bob", crossing)) }
        )
        val served = listOf(async { serve(bob, one.second) }, async { serve(alice, two.second) }).awaitAll()
        one.second.close()
        two.second.close()
        val results = dialled.awaitAll().zip(served)

        assertTrue(true to true in results, "results were $results")
        assertEquals(listOf("From alice", "From bob"), titles(alice))
        assertEquals(listOf("From alice", "From bob"), titles(bob))

        bob.items.create(ItemContent.Note(title = "Later"))
        val later = connectedPipes()
        assertEquals(listOf(true, true), listOf(
            async { dial(bob, alice, later.first) },
            async { serve(alice, later.second) }
        ).awaitAll())
        assertEquals(listOf("From alice", "From bob", "Later"), titles(alice))
    }

    @Test
    fun `two devices that dial each other at the same moment both end up in sync`() = crossed(null)

    @Test
    fun `a peer that hangs up on the first link is still served on the second`() = crossed("alice")

    @Test
    fun `a peer that hangs up on the second link is still served on the first`() = crossed("bob")

    @Test
    fun `services that dial each other need no later attempt`() = runTest {
        val (alice, bob) = pairedNodes()
        val crossing = Crossing()
        val network = mutableMapOf<String, suspend (Connection) -> Unit>()
        val transports = listOf(alice to bob, bob to alice).map { (node, peer) ->
            node.devices.updateAddresses(peer.deviceId, "tor://${peer.label}", null)
            CrossingTransport(node.label, network, crossing, backgroundScope).also { node.transports.register(it) }
        }
        alice.service.start()
        bob.service.start()
        runCurrent()

        alice.service.syncNow()
        bob.service.syncNow()
        advanceTimeBy(100_000L)

        assertEquals(listOf(1, 1), transports.map { it.dials })
        assertEquals(listOf("From alice", "From bob"), titles(alice))
        assertEquals(listOf("From alice", "From bob"), titles(bob))
        assertEquals(SyncOutcome.Succeeded, alice.service.statusOf(bob.deviceId).outcome)
        assertEquals(SyncOutcome.Succeeded, bob.service.statusOf(alice.deviceId).outcome)
    }
}
