package net.wault.db

import app.cash.sqldelight.db.QueryResult
import java.io.File
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Proxy
import java.nio.file.Files
import java.sql.Connection
import java.sql.DriverManager
import java.sql.SQLException
import java.util.Collections
import java.util.Properties
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ClosingSqliteDriverRiskTest {
    private val root: File = Files.createTempDirectory("wault-closing-driver-risk").toFile()
    private val databaseFile = File(root, "wault.db")
    private val url = "jdbc:sqlite:${databaseFile.absolutePath}"

    @AfterTest
    fun cleanUp() {
        root.deleteRecursively()
    }

    private class Tracked(val real: Connection, val failClose: AtomicBoolean)

    private fun trackingFactory(created: MutableList<Tracked>, failClose: () -> Boolean = { false }): (String, Properties) -> Connection =
        { address, properties ->
            val real = DriverManager.getConnection(address, properties)
            val tracked = Tracked(real, AtomicBoolean(failClose()))
            created.add(tracked)
            Proxy.newProxyInstance(Connection::class.java.classLoader, arrayOf(Connection::class.java)) { proxy, method, args ->
                if (method.name == "equals") return@newProxyInstance proxy === args?.get(0)
                if (method.name == "hashCode") return@newProxyInstance System.identityHashCode(proxy)
                if (method.name == "close" && tracked.failClose.getAndSet(false)) throw SQLException("synthetic close failure")
                try {
                    method.invoke(real, *(args ?: emptyArray()))
                } catch (failure: InvocationTargetException) {
                    throw failure.targetException
                }
            } as Connection
        }

    private fun databaseFiles() = listOf("wault.db", "wault.db-wal", "wault.db-shm", "wault.db-journal").map { File(root, it) }

    private fun deleteAll() {
        databaseFiles().filter { it.exists() }.forEach { Files.delete(it.toPath()) }
    }

    private fun countRows(driver: ClosingSqliteDriver): Long = driver.executeQuery(null, "SELECT COUNT(*) FROM probe", { cursor ->
        cursor.next()
        QueryResult.Value(cursor.getLong(0)!!)
    }, 0).value

    private fun schema(driver: ClosingSqliteDriver) {
        driver.execute(null, "CREATE TABLE probe(value INTEGER)", 0)
    }

    @Test
    fun `a connection that fails to close is reported and stays tracked`() {
        val created = Collections.synchronizedList(mutableListOf<Tracked>())
        val driver = ClosingSqliteDriver(url, Properties(), trackingFactory(created))
        schema(driver)
        thread { WaultDb(driver).transaction { driver.execute(null, "INSERT INTO probe VALUES(1)", 0) } }.join()
        created.forEach { it.failClose.set(!it.real.isClosed) }
        assertFailsWith<SQLException> { driver.close() }
        assertEquals(1, driver.openConnectionCount(), "a connection that did not close must stay visible")
        driver.close()
        assertEquals(0, driver.openConnectionCount())
        assertTrue(created.all { it.real.isClosed })
        deleteAll()
    }

    @Test
    fun `a statement connection that fails to close stays tracked until the driver closes`() {
        val created = Collections.synchronizedList(mutableListOf<Tracked>())
        val failNext = AtomicBoolean(false)
        val driver = ClosingSqliteDriver(url, Properties(), trackingFactory(created) { failNext.getAndSet(false) })
        schema(driver)
        failNext.set(true)
        assertFailsWith<SQLException> { driver.execute(null, "INSERT INTO probe VALUES(1)", 0) }
        assertEquals(1, driver.openConnectionCount(), "the failed connection must not disappear from tracking")
        driver.close()
        assertEquals(0, driver.openConnectionCount())
        assertTrue(created.all { it.real.isClosed })
        deleteAll()
    }

    @Test
    fun `closing twice is harmless`() {
        val driver = ClosingSqliteDriver(url)
        schema(driver)
        driver.close()
        driver.close()
        assertEquals(0, driver.openConnectionCount())
        deleteAll()
    }

    @Test
    fun `concurrent work and close leave no connection open`() {
        repeat(5) { round ->
            val created = Collections.synchronizedList(mutableListOf<Tracked>())
            val driver = ClosingSqliteDriver(url, Properties(), trackingFactory(created))
            schema(driver)
            val start = CountDownLatch(1)
            val workers = (1..6).map { index ->
                thread {
                    start.await()
                    repeat(200) {
                        runCatching {
                            if (index % 2 == 0) WaultDb(driver).transaction { driver.execute(null, "INSERT INTO probe VALUES($index)", 0) }
                            else countRows(driver)
                        }
                    }
                }
            }
            start.countDown()
            Thread.sleep(5L + round * 3)
            driver.close()
            workers.forEach { it.join() }
            driver.close()
            assertEquals(0, driver.openConnectionCount(), "round $round")
            assertTrue(created.all { it.real.isClosed }, "round $round: every created connection must be closed")
            deleteAll()
        }
    }

    @Test
    fun `close during an active transaction releases the database and discards the transaction`() {
        val driver = ClosingSqliteDriver(url)
        schema(driver)
        val inside = CountDownLatch(1)
        val closed = CountDownLatch(1)
        val lateWrite = AtomicInteger(0)
        val holder = thread {
            runCatching {
                WaultDb(driver).transaction {
                    driver.execute(null, "INSERT INTO probe VALUES(1)", 0)
                    inside.countDown()
                    closed.await(10, TimeUnit.SECONDS)
                    runCatching { driver.execute(null, "INSERT INTO probe VALUES(2)", 0) }.onSuccess { lateWrite.incrementAndGet() }
                }
            }
        }
        assertTrue(inside.await(10, TimeUnit.SECONDS))
        driver.close()
        closed.countDown()
        holder.join()
        assertEquals(0, lateWrite.get(), "a closed driver must not accept writes")
        assertEquals(0, driver.openConnectionCount())
        val reopened = ClosingSqliteDriver(url)
        assertEquals(0L, countRows(reopened), "the interrupted transaction must not be committed")
        reopened.close()
        deleteAll()
    }

    @Test
    fun `a failed commit does not keep the database open after close`() {
        val driver = ClosingSqliteDriver(url)
        schema(driver)
        val failure = AtomicBoolean(false)
        thread {
            runCatching {
                WaultDb(driver).transaction {
                    driver.execute(null, "INSERT INTO probe VALUES(1)", 0)
                    driver.execute(null, "COMMIT", 0)
                }
            }.onFailure { failure.set(true) }
        }.join()
        assertTrue(failure.get(), "ending a transaction that is no longer active must fail")
        driver.close()
        assertEquals(0, driver.openConnectionCount())
        deleteAll()
        assertFalse(databaseFiles().any { it.exists() })
    }

    @Test
    fun `a thread that held a connection cannot recreate the database after close`() {
        val driver = ClosingSqliteDriver(url)
        schema(driver)
        val ready = CountDownLatch(1)
        val proceed = CountDownLatch(1)
        val outcome = AtomicBoolean(false)
        val worker = thread {
            WaultDb(driver).transaction { driver.execute(null, "INSERT INTO probe VALUES(1)", 0) }
            ready.countDown()
            proceed.await(10, TimeUnit.SECONDS)
            outcome.set(runCatching { driver.execute(null, "CREATE TABLE late(value INTEGER)", 0) }.isFailure)
        }
        assertTrue(ready.await(10, TimeUnit.SECONDS))
        driver.close()
        deleteAll()
        proceed.countDown()
        worker.join()
        assertTrue(outcome.get(), "work after close must fail")
        assertFalse(databaseFile.exists(), "a closed driver must not recreate the database file")
    }
}
