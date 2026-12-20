package net.wault

import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import net.wault.crypto.KdfParams
import net.wault.crypto.platformCrypto
import net.wault.db.DriverFactory
import net.wault.db.WaultDb
import net.wault.security.AutoLock
import net.wault.security.FileVault
import kotlinx.coroutines.runBlocking
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class DesktopLockWatcherTest {

    private val wall = AtomicLong(2_000_000L)
    private val monotonic = AtomicLong(90_000L)
    private val opened = mutableListOf<AppContainer>()

    @AfterTest
    fun tearDown() {
        opened.forEach { runCatching { runBlocking { it.close() } } }
        opened.clear()
    }

    private fun newContainer(choice: Int): AppContainer {
        val vault = FileVault(
            rootDir = Files.createTempDirectory("wault-desktop-watcher").toFile(),
            crypto = platformCrypto(),
            kdfParams = KdfParams(memoryKib = 1024, iterations = 1, parallelism = 1)
        )
        vault.setup("synthetic watcher master password")
        val factory = object : DriverFactory {
            override fun create(path: String): SqlDriver =
                JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { WaultDb.Schema.create(it) }
        }
        return AppContainer(factory, vault, clock = { wall.get() }, monotonicClock = { monotonic.get() })
            .also {
                opened.add(it)
                it.secrets.setAutoLockSeconds(choice)
            }
    }

    private fun watcherFor(container: AppContainer) =
        DesktopLockWatcher(current = { container }, wallClock = { wall.get() }, monotonicClock = { monotonic.get() })

    private fun elapse(seconds: Long) {
        wall.addAndGet(seconds * 1000L)
        monotonic.addAndGet(seconds * 1000L)
    }

    @Test
    fun `losing focus to another application locks an immediate vault`() {
        val container = newContainer(AutoLock.IMMEDIATE)
        watcherFor(container).focusLost(toOwnWindow = false)
        assertFalse(container.vault.isUnlocked())
    }

    @Test
    fun `focus moving to one of our own windows is not leaving the app`() {
        val container = newContainer(AutoLock.IMMEDIATE)
        val watcher = watcherFor(container)
        watcher.focusLost(toOwnWindow = true)
        assertTrue(container.vault.isUnlocked())
        assertTrue(container.isAppInForeground.value)
    }

    @Test
    fun `minimising starts the background timeout and coming back after it locks`() {
        val container = newContainer(60)
        val watcher = watcherFor(container)
        watcher.iconified()
        assertFalse(container.isAppInForeground.value)
        elapse(30)
        watcher.deiconified()
        watcher.focusGained()
        assertTrue(container.vault.isUnlocked())
        watcher.iconified()
        elapse(61)
        watcher.deiconified()
        watcher.focusGained()
        assertFalse(container.vault.isUnlocked())
    }

    @Test
    fun `a background timeout fires on the tick without the window coming back`() {
        val container = newContainer(30)
        val watcher = watcherFor(container)
        watcher.focusLost(toOwnWindow = false)
        elapse(31)
        watcher.tick()
        assertFalse(container.isSessionValid())
        assertFalse(container.vault.isUnlocked())
    }

    @Test
    fun `system sleep and session lock count as leaving the app`() {
        val sleeping = newContainer(AutoLock.IMMEDIATE)
        watcherFor(sleeping).systemSleep()
        assertFalse(sleeping.vault.isUnlocked())

        val sessionLocked = newContainer(AutoLock.IMMEDIATE)
        watcherFor(sessionLocked).sessionDeactivated()
        assertFalse(sessionLocked.vault.isUnlocked())
    }

    @Test
    fun `waking after a long sleep locks a timed vault`() {
        val container = newContainer(5 * 60)
        val watcher = watcherFor(container)
        watcher.systemSleep()
        wall.addAndGet(10L * 60L * 1000L)
        watcher.systemWake()
        watcher.tick()
        assertFalse(container.vault.isUnlocked())
    }

    @Test
    fun `a sleep the operating system did not report is detected from the clocks`() {
        val immediate = newContainer(AutoLock.IMMEDIATE)
        val first = watcherFor(immediate)
        first.tick()
        wall.addAndGet(2L * 60L * 60L * 1000L)
        monotonic.addAndGet(1_000L)
        first.tick()
        assertFalse(immediate.vault.isUnlocked())

        val timed = newContainer(15 * 60)
        val second = watcherFor(timed)
        second.tick()
        wall.addAndGet(2L * 60L * 60L * 1000L)
        monotonic.addAndGet(1_000L)
        second.tick()
        assertFalse(timed.vault.isUnlocked())
    }

    @Test
    fun `input keeps an active window open and idleness locks it`() {
        val container = newContainer(60)
        val watcher = watcherFor(container)
        repeat(10) {
            elapse(45)
            watcher.userInput()
            watcher.tick()
        }
        assertTrue(container.vault.isUnlocked())
        elapse(61)
        watcher.tick()
        assertFalse(container.vault.isUnlocked())
    }

    @Test
    fun `input while the window is in the background does not extend the session`() {
        val container = newContainer(60)
        val watcher = watcherFor(container)
        watcher.focusLost(toOwnWindow = false)
        elapse(40)
        watcher.userInput()
        elapse(21)
        watcher.tick()
        assertFalse(container.vault.isUnlocked())
    }

    @Test
    fun `never keeps the vault open through every desktop event`() {
        val container = newContainer(AutoLock.NEVER)
        val watcher = watcherFor(container)
        watcher.focusLost(toOwnWindow = false)
        watcher.iconified()
        watcher.systemSleep()
        wall.addAndGet(48L * 60L * 60L * 1000L)
        watcher.systemWake()
        watcher.deiconified()
        watcher.focusGained()
        watcher.tick()
        assertTrue(container.vault.isUnlocked())
    }
}
