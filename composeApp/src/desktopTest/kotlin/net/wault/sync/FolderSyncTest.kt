package net.wault.sync

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.test.runTest
import net.wault.item.ItemContent
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
class FolderSyncTest {

    private val opened = mutableListOf<SyncNode>()

    @AfterTest
    fun tearDown() {
        opened.forEach { it.close() }
        opened.clear()
    }

    private fun CoroutineScope.nodes(): Pair<SyncNode, SyncNode> {
        val alice = SyncNode("alice", this, AtomicLong(1_000L))
        val bob = SyncNode("bob", this, AtomicLong(500_000L))
        opened += listOf(alice, bob)
        alice.vault.setup("synthetic master password")
        bob.vault.setup("synthetic other password")
        bob.vault.adoptDataKey(alice.vault.withDataKey { it.copyOf() }, "synthetic other password")
        listOf(alice, bob).forEach { it.items.load(); it.folders.load() }
        pair(alice, bob)
        return alice to bob
    }

    private suspend fun CoroutineScope.exchange(left: SyncNode, right: SyncNode) {
        val (a, b) = connectedPipes()
        assertTrue(
            listOf(
                async { left.service.exchange(a, right.deviceId, true) },
                async { right.service.exchange(b, left.deviceId, false) }
            ).awaitAll().all { it }
        )
    }

    private fun SyncNode.shown() = folders.folders.value.map { it.name to it.icon }

    @Test
    fun `a folder arrives with its name icon and items`() = runTest {
        val (alice, bob) = nodes()
        val folder = alice.folders.create("Bank", "bank")
        alice.items.create(ItemContent.Note(title = "inside"), folderId = folder.id)
        exchange(alice, bob)
        assertEquals(listOf("Bank" to "bank"), bob.shown())
        assertEquals(folder.id, bob.items.items.value.single().folderId)

        bob.folders.update(folder.id, "Banks", "work")
        exchange(alice, bob)
        assertEquals(listOf("Banks" to "work"), alice.shown())

        alice.folders.delete(folder.id)
        exchange(bob, alice)
        assertEquals(emptyList(), bob.shown())
        exchange(alice, bob)
        assertEquals(emptyList(), alice.shown())
    }

    @Test
    fun `the later folder edit wins on both sides`() = runTest {
        val (alice, bob) = nodes()
        val folder = alice.folders.create("First")
        exchange(alice, bob)
        alice.folders.rename(folder.id, "From alice")
        bob.folders.rename(folder.id, "From bob")
        exchange(alice, bob)
        assertEquals(listOf("From bob"), alice.folders.folders.value.map { it.name })
        assertEquals(alice.shown(), bob.shown())
    }

    @Test
    fun `folders made before folder sync existed are sent once`() = runTest {
        val (alice, bob) = nodes()
        alice.folders.create("Older")
        alice.db.waultDbQueries.upsertSyncCursor(bob.deviceId, 0L, 9_000_000L)
        exchange(alice, bob)
        assertEquals(listOf("Older"), bob.folders.folders.value.map { it.name })
        exchange(alice, bob)
        assertTrue(alice.engine.preparePush(bob.deviceId, 0).message.deltas.isEmpty())
    }

    @Test
    fun `an unreadable folder never replaces a readable one`() = runTest {
        val (alice, bob) = nodes()
        val folder = alice.folders.create("Readable")
        val row = alice.db.waultDbQueries.selectFolder(folder.id).executeAsOne()
        val damaged = RecordDelta(
            RecordKind.Folder, row.id, ByteArray(row.payload.size), row.revision + 1, row.createdAt, row.updatedAt + 1, bob.deviceId, false
        )
        alice.engine.applyIncoming(listOf(damaged), bob.deviceId)
        alice.folders.load()
        assertEquals(listOf("Readable"), alice.folders.folders.value.map { it.name })
    }
}
