package net.wault.db

import app.cash.sqldelight.db.QueryResult
import java.io.File
import java.nio.file.Files
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ClosingSqliteDriverTest {
    private val root: File = Files.createTempDirectory("wault-closing-driver").toFile()

    @AfterTest
    fun cleanUp() {
        root.deleteRecursively()
    }

    private fun countRows(driver: ClosingSqliteDriver): Long = driver.executeQuery(null, "SELECT COUNT(*) FROM probe", { cursor ->
        cursor.next()
        QueryResult.Value(cursor.getLong(0)!!)
    }, 0).value

    @Test
    fun `a transaction finished on another thread leaves no connection open after close`() {
        val path = File(root, "wault.db").absolutePath
        val driver = platformDriverFactory().create(path) as ClosingSqliteDriver
        driver.execute(null, "CREATE TABLE probe(value INTEGER)", 0)
        val db = WaultDb(driver)
        (1..3).map { index ->
            thread { db.transaction { driver.execute(null, "INSERT INTO probe VALUES($index)", 0) } }
        }.forEach { it.join() }
        assertEquals(3L, countRows(driver))
        assertTrue(driver.openConnectionCount() > 0, "a finished transaction keeps its thread connection until close")
        driver.close()
        assertEquals(0, driver.openConnectionCount())
        listOf("wault.db", "wault.db-wal", "wault.db-shm").map { File(root, it) }.filter { it.exists() }.forEach { file ->
            Files.delete(file.toPath())
        }
        assertFalse(File(root, "wault.db").exists())
    }

    @Test
    fun `a closed driver refuses new work instead of reopening the database`() {
        val path = File(root, "wault.db").absolutePath
        val driver = platformDriverFactory().create(path) as ClosingSqliteDriver
        driver.close()
        File(path).delete()
        assertFailsWith<IllegalStateException> { driver.execute(null, "CREATE TABLE probe(value INTEGER)", 0) }
        assertFalse(File(path).exists(), "a closed driver must not recreate the database file")
    }

    @Test
    fun `statements outside a transaction release their connection`() {
        val driver = platformDriverFactory().create(File(root, "wault.db").absolutePath) as ClosingSqliteDriver
        driver.execute(null, "CREATE TABLE probe(value INTEGER)", 0)
        thread { driver.execute(null, "INSERT INTO probe VALUES(1)", 0) }.join()
        assertEquals(1L, countRows(driver))
        assertEquals(0, driver.openConnectionCount())
        driver.close()
    }
}
