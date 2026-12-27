package net.wault.db

import net.wault.crypto.KdfParams
import net.wault.crypto.platformCrypto
import net.wault.folder.FolderManager
import net.wault.item.ItemCodec
import net.wault.item.ItemContent
import net.wault.item.ItemManager
import net.wault.security.FileVault
import net.wault.sync.SyncEngine
import java.io.File
import java.nio.file.Files
import java.sql.SQLException
import java.util.Collections
import java.util.Properties
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ConcurrentTransactionTest {
    private val root: File = Files.createTempDirectory("wault-concurrent-transaction").toFile()
    private val path = File(root, "wault.db").absolutePath
    private val driver = platformDriverFactory().create(path) as ClosingSqliteDriver
    private val db = WaultDb(driver)
    private val queries = db.waultDbQueries

    @AfterTest
    fun cleanUp() {
        driver.close()
        root.deleteRecursively()
    }

    private fun WaultDb.number(key: String): Int? = waultDbQueries.getKv(key).executeAsOneOrNull()?.single()?.toInt()

    private fun WaultDb.put(key: String, value: Int) {
        waultDbQueries.putKv(key, byteArrayOf(value.toByte()))
    }

    private fun startWriter(release: CountDownLatch): Thread {
        val writing = CountDownLatch(1)
        val writer = thread {
            queries.transaction {
                db.put("first", 1)
                writing.countDown()
                release.await(10, TimeUnit.SECONDS)
            }
        }
        assertTrue(writing.await(10, TimeUnit.SECONDS))
        return writer
    }

    private fun whileAnotherWrites(body: () -> Unit) {
        val release = CountDownLatch(1)
        val writer = startWriter(release)
        val timer = thread {
            Thread.sleep(500)
            release.countDown()
        }
        try {
            body()
        } finally {
            timer.join()
            writer.join(10_000)
        }
        assertFalse(writer.isAlive)
    }

    private fun runTogether(vararg bodies: () -> Unit) {
        val failures = Collections.synchronizedList(mutableListOf<Throwable>())
        val threads = bodies.map { body ->
            thread(isDaemon = true) { runCatching(body).onFailure(failures::add) }
        }
        threads.forEach { it.join(60_000) }
        assertTrue(threads.none { it.isAlive }, "a thread never finished")
        assertEquals(emptyList(), failures.map { it.toString() })
    }

    @Test
    fun `a transaction that reads first waits for another writer`() {
        whileAnotherWrites {
            queries.transaction {
                assertNull(db.number("second"))
                db.put("second", 2)
            }
        }
        assertEquals(1, db.number("first"))
        assertEquals(2, db.number("second"))
    }

    @Test
    fun `a nested transaction shares the lock and sees what the other writer left`() {
        whileAnotherWrites {
            val seen = queries.transactionWithResult {
                val before = db.number("first")
                queries.transaction { db.put("second", 2) }
                before
            }
            assertEquals(1, seen)
        }
        assertEquals(2, db.number("second"))
    }

    @Test
    fun `a nested rollback undoes the whole transaction and frees the lock`() {
        assertFailsWith<IllegalStateException> {
            queries.transaction {
                db.put("outer", 1)
                queries.transaction {
                    db.put("inner", 2)
                    error("synthetic failure")
                }
            }
        }
        assertNull(db.number("outer"))
        assertNull(db.number("inner"))
        runTogether({ queries.transaction { db.put("after", 3) } })
        assertEquals(3, db.number("after"))
    }

    @Test
    fun `counting in transactions loses nothing`() {
        val count: () -> Unit = {
            repeat(25) { queries.transaction { db.put("count", (db.number("count") ?: 0) + 1) } }
        }
        runTogether(count, count, count, count)
        assertEquals(100, db.number("count"))
    }

    @Test
    fun `reading outside a transaction does not wait for a writer`() {
        db.put("first", 7)
        val release = CountDownLatch(1)
        val writer = startWriter(release)
        try {
            assertEquals(7, db.number("first"))
            assertTrue(writer.isAlive)
        } finally {
            release.countDown()
            writer.join(10_000)
        }
        assertEquals(1, db.number("first"))
    }

    @Test
    fun `a transaction that could not start leaves nothing behind on its thread`() {
        val impatient = ClosingSqliteDriver("jdbc:sqlite:$path", Properties().apply { setProperty("busy_timeout", "100") })
        val other = WaultDb(impatient)
        val release = CountDownLatch(1)
        val writer = startWriter(release)
        try {
            assertFailsWith<SQLException> { other.waultDbQueries.transaction { other.put("second", 2) } }
            assertNull(impatient.currentTransaction())
            assertEquals(0, impatient.openConnectionCount())
        } finally {
            release.countDown()
            writer.join(10_000)
        }
        other.waultDbQueries.transaction { other.put("second", 3) }
        assertEquals(3, db.number("second"))
        impatient.close()
    }

    @Test
    fun `received changes and local changes made together are all kept`() {
        val crypto = platformCrypto()
        val vault = FileVault(File(root, "vault"), crypto, KdfParams(memoryKib = 1024, iterations = 1, parallelism = 1))
        vault.setup("synthetic master password")
        val time = AtomicLong(1_000)
        val clock = { time.incrementAndGet() }
        val codec = ItemCodec(crypto)
        val items = ItemManager(db, crypto, vault, codec, { "synthetic-device" }, clock)
        val folders = FolderManager(db, crypto, vault, codec, { "synthetic-device" }, clock)
        val engine = SyncEngine(db, crypto, items, folders, clock)
        val shared = items.create(ItemContent.Note(title = "shared", body = ""))
        val incoming = engine.localSnapshot().values.single()
        runTogether(
            { repeat(20) { vault.withOpenSession { items.create(ItemContent.Note(title = "local $it", body = "")) } } },
            { repeat(20) { engine.applyIncoming(listOf(incoming.copy(id = "received-$it")), "synthetic-peer") } },
            { repeat(20) { engine.applyIncoming(listOf(incoming.copy(revision = incoming.revision)), "synthetic-peer") } }
        )
        val stored = engine.localSnapshot().values.map { it.id }
        assertEquals(41, stored.size)
        assertEquals(20, stored.count { it.startsWith("received-") })
        assertTrue(shared.id in stored)
    }
}
