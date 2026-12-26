package net.wault.sync

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.test.runTest
import net.wault.item.ItemContent
import net.wault.transport.Connection
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

private const val AHEAD = 10_000_000L
private const val BEHIND = 1_000L

private class HookedConnection(private val inner: Connection, private val onReceived: () -> Unit) : Connection by inner {
    override suspend fun receive(): ByteArray? = inner.receive().also { onReceived() }
}

@OptIn(ExperimentalCoroutinesApi::class)
class SyncCursorTest {

    private val opened = mutableListOf<SyncNode>()

    @AfterTest
    fun tearDown() {
        opened.forEach { it.close() }
        opened.clear()
    }

    private fun CoroutineScope.nodes(vararg clocks: Pair<String, Long>): List<SyncNode> {
        val nodes = clocks.map { (label, start) -> SyncNode(label, this, AtomicLong(start)) }
        opened += nodes
        nodes.first().vault.setup("synthetic master password")
        val key = nodes.first().vault.withDataKey { it.copyOf() }
        nodes.drop(1).forEach { it.vault.setup("synthetic other password"); it.vault.adoptDataKey(key, "synthetic other password") }
        nodes.forEach { it.items.load() }
        return nodes
    }

    private suspend fun CoroutineScope.exchange(
        initiator: SyncNode,
        responder: SyncNode,
        onInitiatorReceived: () -> Unit = {},
        onResponderReceived: () -> Unit = {}
    ) {
        val (left, right) = connectedPipes()
        val results = listOf(
            async { initiator.service.exchange(HookedConnection(left, onInitiatorReceived), responder.deviceId, true) },
            async { responder.service.exchange(HookedConnection(right, onResponderReceived), initiator.deviceId, false) }
        ).awaitAll()
        assertTrue(results.all { it })
    }

    private fun SyncNode.note(title: String) = items.create(ItemContent.Note(title = title, body = ""))

    private fun SyncNode.titles() = items.items.value.map { it.title }.toSet()

    @Test
    fun `a change made with a slower clock still reaches the peer`() = runTest {
        for (behindStarts in listOf(true, false)) {
            val (ahead, behind) = nodes("ahead" to AHEAD, "behind" to BEHIND)
            pair(ahead, behind)
            ahead.note("from ahead")
            exchange(if (behindStarts) behind else ahead, if (behindStarts) ahead else behind)
            val created = behind.note("from behind")
            exchange(if (behindStarts) behind else ahead, if (behindStarts) ahead else behind)
            assertEquals(setOf("from ahead", "from behind"), ahead.titles())

            behind.items.update(created.id) { ItemContent.Note(title = "edited behind", body = "") }
            exchange(if (behindStarts) behind else ahead, if (behindStarts) ahead else behind)
            assertEquals(setOf("from ahead", "edited behind"), ahead.titles())

            behind.items.delete(created.id)
            exchange(if (behindStarts) behind else ahead, if (behindStarts) ahead else behind)
            assertEquals(setOf("from ahead"), ahead.titles())
        }
    }

    @Test
    fun `changes made while an exchange is running are sent by the next one`() = runTest {
        for ((left, right) in listOf(AHEAD to BEHIND, BEHIND to AHEAD, BEHIND to BEHIND)) {
            val (alice, bob) = nodes("alice" to left, "bob" to right)
            pair(alice, bob)
            alice.note("first from alice")
            bob.note("first from bob")
            exchange(alice, bob)
            var count = 0
            exchange(
                alice, bob,
                onInitiatorReceived = { alice.note("alice ${count++}") },
                onResponderReceived = { bob.note("bob ${count++}") }
            )
            exchange(alice, bob)
            assertTrue(count > 4)
            assertEquals(count + 2, alice.titles().size)
            assertEquals(alice.titles(), bob.titles())
        }
    }

    @Test
    fun `an old change received from one peer is passed on to another`() = runTest {
        val (alice, bob, carol) = nodes("alice" to BEHIND, "bob" to AHEAD, "carol" to AHEAD)
        pair(alice, bob)
        pair(bob, carol)
        bob.note("from bob")
        exchange(bob, carol)
        alice.note("from alice")
        exchange(alice, bob)
        exchange(bob, carol)
        assertEquals(setOf("from bob", "from alice"), carol.titles())
    }

    @Test
    fun `an unchanged vault sends nothing again`() = runTest {
        val (alice, bob) = nodes("alice" to AHEAD, "bob" to BEHIND)
        pair(alice, bob)
        alice.note("from alice")
        bob.note("from bob")
        repeat(3) { exchange(alice, bob) }
        assertTrue(alice.engine.preparePush(bob.deviceId, 0).message.deltas.isEmpty())
        assertTrue(bob.engine.preparePush(alice.deviceId, 0).message.deltas.isEmpty())
    }

    @Test
    fun `cursors written by an earlier version are reopened once`() = runTest {
        val (alice, bob) = nodes("alice" to BEHIND, "bob" to BEHIND)
        pair(alice, bob)
        alice.note("skipped earlier")
        alice.db.waultDbQueries.upsertSyncCursor(bob.deviceId, 0L, AHEAD)
        exchange(alice, bob)
        assertEquals(setOf("skipped earlier"), bob.titles())
        exchange(alice, bob)
        assertTrue(alice.engine.preparePush(bob.deviceId, 0).message.deltas.isEmpty())
    }

    @Test
    fun `an unreadable incoming record never replaces a readable one`() = runTest {
        val (alice, bob) = nodes("alice" to BEHIND, "bob" to BEHIND)
        val kept = alice.note("readable")
        val row = alice.db.waultDbQueries.selectItem(kept.id).executeAsOne()
        val damaged = RecordDelta(
            RecordKind.Item, kept.id, row.payload.copyOf().also { it[it.size - 1] = (it[it.size - 1] + 1).toByte() },
            row.revision + 1, row.createdAt, row.updatedAt + 1, bob.deviceId, false
        )
        alice.engine.applyIncoming(listOf(damaged), bob.deviceId)
        assertEquals(setOf("readable"), alice.titles())
        alice.items.load()
        assertEquals(setOf("readable"), alice.titles())
    }
}
