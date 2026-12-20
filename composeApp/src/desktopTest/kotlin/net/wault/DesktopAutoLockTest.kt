package net.wault

import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import net.wault.crypto.KdfParams
import net.wault.crypto.platformCrypto
import net.wault.db.DriverFactory
import net.wault.db.WaultDb
import net.wault.security.AutoLock
import net.wault.security.FileVault
import net.wault.security.UnlockOutcome
import kotlinx.coroutines.runBlocking
import java.io.File
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

private val DESKTOP_FAST_KDF = KdfParams(memoryKib = 1024, iterations = 1, parallelism = 1)
private const val DESKTOP_PASSWORD = "synthetic desktop master password"

class DesktopAutoLockTest {

    private val wall = AtomicLong(1_000_000L)
    private val monotonic = AtomicLong(50_000L)
    private val opened = mutableListOf<AppContainer>()

    @AfterTest
    fun tearDown() {
        opened.forEach { runCatching { runBlocking { it.close() } } }
        opened.clear()
    }

    private fun newVault(root: File = Files.createTempDirectory("wault-desktop-autolock").toFile()): FileVault =
        FileVault(rootDir = root, crypto = platformCrypto(), kdfParams = DESKTOP_FAST_KDF)

    private fun newContainer(vault: FileVault = newVault().also { it.setup(DESKTOP_PASSWORD) }): AppContainer {
        val factory = object : DriverFactory {
            override fun create(path: String): SqlDriver =
                JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { WaultDb.Schema.create(it) }
        }
        return AppContainer(factory, vault, clock = { wall.get() }, monotonicClock = { monotonic.get() })
            .also { opened.add(it) }
    }

    private fun elapse(seconds: Long) {
        wall.addAndGet(seconds * 1000L)
        monotonic.addAndGet(seconds * 1000L)
    }

    @Test
    fun `every finite choice locks an idle foreground window once it has passed`() {
        AutoLock.OPTIONS.filter { it > 0 }.forEach { seconds ->
            val container = newContainer()
            container.secrets.setAutoLockSeconds(seconds)
            container.onUserActivity()
            elapse(seconds - 1L)
            assertFalse(container.checkIdle(), "locked early for $seconds")
            assertTrue(container.vault.isUnlocked())
            elapse(1)
            assertTrue(container.checkIdle(), "did not lock for $seconds")
            assertFalse(container.vault.isUnlocked())
            assertTrue(container.lockRequested.value)
        }
    }

    @Test
    fun `user activity postpones the inactivity lock`() {
        val container = newContainer()
        container.secrets.setAutoLockSeconds(60)
        container.onUserActivity()
        repeat(5) {
            elapse(50)
            container.onUserActivity()
            assertFalse(container.checkIdle())
        }
        assertTrue(container.vault.isUnlocked())
        elapse(60)
        assertTrue(container.checkIdle())
        assertFalse(container.vault.isUnlocked())
    }

    @Test
    fun `immediate and never do not lock a foreground window on inactivity`() {
        listOf(AutoLock.IMMEDIATE, AutoLock.NEVER).forEach { choice ->
            val container = newContainer()
            container.secrets.setAutoLockSeconds(choice)
            container.onUserActivity()
            elapse(60L * 60L * 24L)
            assertFalse(container.checkIdle())
            assertTrue(container.vault.isUnlocked())
        }
    }

    @Test
    fun `a new choice applies to the running idle period at once`() {
        val container = newContainer()
        container.secrets.setAutoLockSeconds(60 * 60)
        container.onUserActivity()
        elapse(45)
        assertFalse(container.checkIdle())
        container.secrets.setAutoLockSeconds(30)
        assertTrue(container.checkIdle())
        assertFalse(container.vault.isUnlocked())
    }

    @Test
    fun `background work is not user activity`() = runBlocking {
        val container = newContainer()
        container.secrets.setAutoLockSeconds(30)
        container.onUserActivity()
        elapse(20)
        container.inSession { container.secrets.setSyncEnabled(false) }
        container.touchSession()
        elapse(10)
        assertTrue(container.checkIdle())
        assertFalse(container.vault.isUnlocked())
    }

    @Test
    fun `setting the wall clock back does not delay a background lock`() {
        val container = newContainer()
        container.secrets.setAutoLockSeconds(60)
        container.onEnterBackground()
        wall.addAndGet(-60L * 60L * 1000L)
        monotonic.addAndGet(61_000L)
        assertFalse(container.isSessionValid())
        assertFalse(container.vault.isUnlocked())
    }

    @Test
    fun `setting the wall clock back does not delay an inactivity lock`() {
        val container = newContainer()
        container.secrets.setAutoLockSeconds(60)
        container.onUserActivity()
        wall.addAndGet(-60L * 60L * 1000L)
        monotonic.addAndGet(60_000L)
        assertTrue(container.checkIdle())
        assertFalse(container.vault.isUnlocked())
    }

    @Test
    fun `time spent asleep counts towards the lock`() {
        val container = newContainer()
        container.secrets.setAutoLockSeconds(5 * 60)
        container.onEnterBackground()
        wall.addAndGet(6L * 60L * 1000L)
        container.onEnterForeground()
        assertFalse(container.vault.isUnlocked())

        val second = newContainer()
        second.secrets.setAutoLockSeconds(5 * 60)
        second.onUserActivity()
        wall.addAndGet(6L * 60L * 1000L)
        assertTrue(second.checkIdle())
        assertFalse(second.vault.isUnlocked())
    }

    @Test
    fun `the auto lock choice survives a restart`() {
        val root = Files.createTempDirectory("wault-desktop-restart").toFile()
        val first = newVault(root)
        first.setup(DESKTOP_PASSWORD)
        first.setAutoLockSeconds(15 * 60)
        first.lock()
        val reopened = newVault(root)
        assertEquals(15 * 60, reopened.autoLockSeconds())
        assertIs<UnlockOutcome.Success>(reopened.unlock(DESKTOP_PASSWORD))
        assertEquals(15 * 60, reopened.autoLockSeconds())
        reopened.lock()
    }

    @Test
    fun `an auto locked vault refuses work and needs the master password again`() = runBlocking {
        val vault = newVault().also { it.setup(DESKTOP_PASSWORD) }
        val container = newContainer(vault)
        container.secrets.setAutoLockSeconds(30)
        container.onUserActivity()
        elapse(30)
        assertTrue(container.checkIdle())
        assertFalse(container.isSessionValid())
        assertNull(container.inSession { container.secrets.isSyncEnabled() })
        assertFalse(vault.unlock("not the synthetic password") is UnlockOutcome.Success)
        assertFalse(vault.isUnlocked())
        assertIs<UnlockOutcome.Success>(vault.unlock(DESKTOP_PASSWORD))
        assertTrue(vault.isUnlocked())
    }

    @Test
    fun `a locked container ignores idle checks and activity`() {
        val container = newContainer()
        container.secrets.setAutoLockSeconds(30)
        container.lockNow()
        container.onUserActivity()
        elapse(31)
        assertFalse(container.checkIdle())
        assertFalse(container.vault.isUnlocked())
    }
}
