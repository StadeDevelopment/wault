package net.wault

import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import kotlinx.coroutines.runBlocking
import net.wault.crypto.KdfParams
import net.wault.crypto.platformCrypto
import net.wault.db.DriverFactory
import net.wault.db.WaultDb
import net.wault.security.FileVault
import net.wault.security.LockPolicy
import net.wault.security.UnlockOutcome
import net.wault.security.Vault
import java.nio.file.Files
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

private const val LOCK_ORDER_PASSWORD = "synthetic lock ordering password"

private class ObservedVault(private val inner: Vault) : Vault by inner {
    var beforeLock: () -> Unit = {}
    var afterLock: () -> Unit = {}

    override fun lock() {
        beforeLock()
        inner.lock()
        afterLock()
    }
}

class LockOrderingTest {

    private val wall = AtomicLong(1_000_000L)
    private val monotonic = AtomicLong(50_000L)
    private val fileVault = FileVault(
        rootDir = Files.createTempDirectory("wault-lock-ordering").toFile(),
        crypto = platformCrypto(),
        kdfParams = KdfParams(memoryKib = 1024, iterations = 1, parallelism = 1)
    ).also { it.setup(LOCK_ORDER_PASSWORD) }
    private val vault = ObservedVault(fileVault)
    private val container = AppContainer(
        object : DriverFactory {
            override fun create(path: String): SqlDriver =
                JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { WaultDb.Schema.create(it) }
        },
        vault,
        clock = { wall.get() },
        monotonicClock = { monotonic.get() }
    ).also { it.secrets.setAutoLockSeconds(60) }

    @AfterTest
    fun tearDown() {
        vault.beforeLock = {}
        vault.afterLock = {}
        runBlocking { container.close() }
    }

    private fun elapse(seconds: Long) {
        wall.addAndGet(seconds * 1000L)
        monotonic.addAndGet(seconds * 1000L)
    }

    private fun armDeadlineWithoutTheExpiryJob() {
        container.onEnterBackground()
        container.isAppInForeground.value = true
        assertNotEquals(LockPolicy.NO_DEADLINE, container.sessionDeadlineMillis())
    }

    private fun recordValidityWhenTheLockStarts(): List<Boolean> {
        val accepted = mutableListOf<Boolean>()
        vault.beforeLock = {
            vault.beforeLock = {}
            accepted += container.isSessionValid()
        }
        return accepted
    }

    private fun unlockAsUser() {
        assertIs<UnlockOutcome.Success>(fileVault.unlock(LOCK_ORDER_PASSWORD))
        container.onUnlockedByUser()
    }

    @Test
    fun `an expired session is refused while its lock is still running`() {
        val accepted = recordValidityWhenTheLockStarts()
        armDeadlineWithoutTheExpiryJob()
        elapse(61)
        container.lockNow()
        assertEquals(listOf(false), accepted)
        assertFalse(container.isSessionValid())
    }

    @Test
    fun `a session the user is locking is refused before the vault closes`() {
        val accepted = recordValidityWhenTheLockStarts()
        container.lockNow()
        assertEquals(listOf(false), accepted)
    }

    @Test
    fun `an expired session is refused while a long operation delays the lock`() {
        armDeadlineWithoutTheExpiryJob()
        elapse(61)
        val locker = thread(start = false) { container.lockNow() }
        val accepted = fileVault.withOpenSession {
            locker.start()
            val limit = System.nanoTime() + TimeUnit.SECONDS.toNanos(30)
            while (!container.lockRequested.value && System.nanoTime() < limit) Thread.onSpinWait()
            assertTrue(container.lockRequested.value)
            assertTrue(fileVault.isUnlocked())
            container.isSessionValid()
        }
        locker.join(TimeUnit.SECONDS.toMillis(30))
        assertEquals(false, accepted)
        assertFalse(fileVault.isUnlocked())
    }

    @Test
    fun `a failed lock leaves the expired session refused`() {
        armDeadlineWithoutTheExpiryJob()
        elapse(61)
        vault.beforeLock = { throw IllegalStateException("synthetic lock failure") }
        container.lockNow()
        assertTrue(fileVault.isUnlocked())
        assertFalse(container.isSessionValid())
    }

    @Test
    fun `a finishing lock keeps the deadline of a newer session`() {
        vault.afterLock = {
            vault.afterLock = {}
            unlockAsUser()
            armDeadlineWithoutTheExpiryJob()
        }
        container.lockNow()
        assertTrue(fileVault.isUnlocked())
        assertFalse(container.lockRequested.value)
        assertNotEquals(LockPolicy.NO_DEADLINE, container.sessionDeadlineMillis())
        assertTrue(container.isSessionValid())
        elapse(61)
        assertFalse(container.isSessionValid())
        assertFalse(fileVault.isUnlocked())
    }

    @Test
    fun `a lock that closes a newer session asks for the password again`() {
        vault.beforeLock = {
            vault.beforeLock = {}
            unlockAsUser()
        }
        container.lockNow()
        assertFalse(fileVault.isUnlocked())
        assertTrue(container.lockRequested.value)
        assertFalse(container.isSessionValid())
    }
}
