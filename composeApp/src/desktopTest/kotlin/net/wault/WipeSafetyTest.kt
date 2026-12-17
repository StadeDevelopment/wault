package net.wault

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import net.wault.crypto.KdfParams
import net.wault.crypto.platformCrypto
import net.wault.db.ClosingSqliteDriver
import net.wault.db.DriverFactory
import net.wault.db.WaultDb
import net.wault.item.ItemContent
import net.wault.security.FileVault
import net.wault.security.UnlockOutcome
import net.wault.security.WipeHooks
import net.wault.security.WipeReport
import net.wault.transport.Connection
import net.wault.transport.TransportInfo
import net.wault.transport.TransportPlugin
import net.wault.transport.TransportType
import net.wault.transport.tor.destroyOnionIdentity
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class WipeSafetyTest {

    private val fastKdf = KdfParams(memoryKib = 1024, iterations = 1, parallelism = 1)
    private val password = "synthetic master password"
    private val duressPassword = "synthetic duress password"
    private val keyLimitMillis = 3_000L
    private val wipeLimitMillis = 30_000L
    private val roots = mutableListOf<File>()
    private val releases = mutableListOf<CompletableDeferred<Unit>>()
    private val background = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    @AfterTest
    fun tearDown() {
        releases.forEach { it.complete(Unit) }
        background.cancel()
        roots.forEach { it.deleteRecursively() }
    }

    private fun newRoot(): File = Files.createTempDirectory("wault-wipe-safety").toFile().also { roots.add(it) }

    private fun vaultIn(root: File, deleteFile: (File) -> Boolean = { it.delete() }) =
        FileVault(rootDir = root, crypto = platformCrypto(), kdfParams = fastKdf, deleteFile = deleteFile)

    private fun memoryDatabase() = object : DriverFactory {
        override fun create(path: String): SqlDriver =
            JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { WaultDb.Schema.create(it) }
    }

    private fun fileDatabase() = object : DriverFactory {
        override fun create(path: String): SqlDriver {
            val fresh = !File(path).exists()
            return ClosingSqliteDriver("jdbc:sqlite:$path").also { if (fresh) WaultDb.Schema.create(it) }
        }
    }

    private fun hooksFor(root: File, clearBiometric: () -> Boolean = { true }, destroyIdentity: (() -> Unit)? = null) =
        WipeHooks(clearBiometric = clearBiometric, destroyIdentity = destroyIdentity ?: { destroyOnionIdentity(root) })

    private fun container(
        vault: FileVault,
        root: File,
        database: DriverFactory = memoryDatabase(),
        hooks: WipeHooks = hooksFor(root)
    ) = AppContainer(database, vault, wipeHooks = hooks)

    private fun plantOnionIdentity(root: File) {
        File(root, "tor").mkdirs()
        File(root, "tor/onion.key").writeText("ED25519-V3:" + "s".repeat(86) + "==")
    }

    private fun keyBytes(root: File): String = File(root, "wault.vault").readText()

    private fun anyFileContains(root: File, needle: String): Boolean =
        root.walkTopDown().filter { it.isFile }.any { file ->
            runCatching { file.readBytes().toString(Charsets.ISO_8859_1).contains(needle) }.getOrDefault(false)
        }

    private fun wrappedKeyOf(root: File): String =
        Regex("\"wrappedDek\":\\{[^}]*\\}").find(keyBytes(root))!!.value

    private class KeyWatch(private val file: File) {
        private val started = System.nanoTime()
        private val goneAt = AtomicLong(-1)
        private val databasePresentWhenKeyGone = AtomicLong(-1)
        private val watcher = thread(isDaemon = true) {
            while (goneAt.get() < 0 && !Thread.currentThread().isInterrupted) {
                if (!file.exists()) {
                    databasePresentWhenKeyGone.set(if (File(file.parentFile, "wault.db").exists()) 1 else 0)
                    goneAt.set((System.nanoTime() - started) / 1_000_000)
                } else {
                    Thread.sleep(2)
                }
            }
        }

        fun millisUntilGone(timeoutMillis: Long): Long {
            watcher.join(timeoutMillis)
            watcher.interrupt()
            return goneAt.get()
        }

        fun databaseStillPresentWhenKeyWentAway(): Boolean = databasePresentWhenKeyGone.get() == 1L
    }

    private inner class StuckTransport(private val onStop: () -> Unit = {}) : TransportPlugin {
        val release = CompletableDeferred<Unit>().also { releases.add(it) }
        override val type = TransportType.TOR
        override val info: StateFlow<TransportInfo> = MutableStateFlow(TransportInfo(TransportType.TOR, "stuck", available = false, running = true))
        override suspend fun start(handler: suspend (Connection) -> Unit) = Unit
        override suspend fun stop() {
            onStop()
            release.await()
        }
        override suspend fun connect(address: String): Connection? = null
        override fun selfAddress(): String? = null
    }

    private class FailingTransport : TransportPlugin {
        override val type = TransportType.TOR
        override val info: StateFlow<TransportInfo> = MutableStateFlow(TransportInfo(TransportType.TOR, "failing", available = true, running = true))
        override suspend fun start(handler: suspend (Connection) -> Unit) = Unit
        override suspend fun stop() {
            throw IllegalStateException("synthetic stop failure")
        }
        override suspend fun connect(address: String): Connection? = null
        override fun selfAddress(): String? = null
    }

    private class SwallowingTransport : TransportPlugin {
        override val type = TransportType.TOR
        override val info: StateFlow<TransportInfo> = MutableStateFlow(TransportInfo(TransportType.TOR, "swallowing", available = true, running = true))
        override suspend fun start(handler: suspend (Connection) -> Unit) = Unit
        override suspend fun stop() {
            try {
                awaitCancellation()
            } catch (cancelled: CancellationException) {
                Unit
            }
        }
        override suspend fun connect(address: String): Connection? = null
        override fun selfAddress(): String? = null
    }

    private inner class PromptTransport : TransportPlugin {
        var stopped = false
        override val type = TransportType.TOR
        override val info: StateFlow<TransportInfo> = MutableStateFlow(TransportInfo(TransportType.TOR, "prompt", available = true, running = true))
        override suspend fun start(handler: suspend (Connection) -> Unit) = Unit
        override suspend fun stop() {
            stopped = true
        }
        override suspend fun connect(address: String): Connection? = null
        override fun selfAddress(): String? = null
    }

    private fun recordTiming(scenario: String, observedKeyMillis: Long, report: WipeReport?) {
        val reported = report?.let {
            " key=${it.keyMaterialMillis} workers=${it.quiesceMillis} database=${it.databaseMillis} total=${it.totalMillis} complete=${it.succeeded}"
        }.orEmpty()
        println("WIPE_TIMING scenario=$scenario keyObserved=$observedKeyMillis$reported")
    }

    private fun wipeInBackground(target: AppContainer) = background.async { target.wipeAllData() }

    private fun wipeWithin(target: AppContainer): WipeReport =
        runBlocking { withTimeout(wipeLimitMillis) { wipeInBackground(target).await() } }

    private fun assertCleanAfterWipe(root: File, vault: FileVault, report: WipeReport) {
        assertFalse(vault.keyMaterialRemains(), "no copy of the vault key file may remain: $report")
        assertFalse(vault.isInitialized(), "a wiped vault must look uninitialised")
        assertFalse(vault.isUnlocked(), "no data key may remain in memory")
        assertEquals(UnlockOutcome.NotInitialized, vaultIn(root).unlock(password), "the old password must open nothing after a wipe")
        assertFalse(File(root, "tor/onion.key").exists(), "the onion identity must be gone")
    }

    @Test
    fun `the key becomes unreadable within three seconds even when Tor never finishes stopping`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        plantOnionIdentity(root)
        val target = container(vault, root)
        val stuck = StuckTransport()
        target.transports.registerAll(listOf(stuck))
        val watch = KeyWatch(File(root, "wault.vault"))

        val pending = wipeInBackground(target)
        val keyMillis = watch.millisUntilGone(keyLimitMillis + 2_000)
        assertTrue(keyMillis in 0 until keyLimitMillis, "the key file stayed readable for $keyMillis ms while Tor was stopping")

        val report = runBlocking { withTimeout(20_000) { pending.await() } }
        recordTiming("tor-never-stops", keyMillis, report)
        assertTrue(report.keyMaterialMillis < keyLimitMillis, "reported key destruction took ${report.keyMaterialMillis} ms")
        assertFalse(report.workersStopped, "a transport that never stopped must be reported, not hidden: $report")
        assertTrue(report.keyMaterialInaccessible && report.keyMaterialRemoved, "key destruction stands on its own: $report")
        assertFalse(report.succeeded, "a wipe whose workers never stopped is not complete: $report")
        assertCleanAfterWipe(root, vault, report)
    }

    @Test
    fun `a transport whose stop fails makes the wipe incomplete but still destroys the key`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        plantOnionIdentity(root)
        val target = container(vault, root)
        target.transports.registerAll(listOf(FailingTransport()))
        val report = wipeWithin(target)
        assertFalse(report.workersStopped, "a failed stop must not be counted as stopped: $report")
        assertFalse(report.succeeded, "a failed stop must not be reported as a complete wipe: $report")
        assertTrue(report.keyMaterialInaccessible && report.keyMaterialRemoved, "$report")
        assertTrue(report.databaseCleared && report.databaseFilesRemoved, "$report")
        assertCleanAfterWipe(root, vault, report)
    }

    @Test
    fun `a transport that swallows the stop timeout is not reported as stopped`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        plantOnionIdentity(root)
        val target = container(vault, root)
        target.transports.registerAll(listOf(SwallowingTransport()))
        val report = wipeWithin(target)
        assertFalse(report.workersStopped, "a stop that only returned after the grace period must not count: $report")
        assertFalse(report.succeeded, "$report")
        assertTrue(report.keyMaterialInaccessible && report.keyMaterialRemoved, "$report")
        assertCleanAfterWipe(root, vault, report)
    }

    @Test
    fun `a transport that outlives the wipe and restores its identity leaves an incomplete wipe`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        plantOnionIdentity(root)
        val target = container(vault, root)
        val stuck = StuckTransport()
        target.transports.registerAll(listOf(stuck))
        val pending = wipeInBackground(target)
        val report = runBlocking { withTimeout(20_000) { pending.await() } }
        stuck.release.complete(Unit)
        plantOnionIdentity(root)
        assertFalse(report.succeeded, "a wipe cannot claim completion while a worker that can restore files is still running: $report")
        assertFalse(report.workersStopped, "$report")
        assertFalse(vault.keyMaterialRemains(), "$report")
    }

    @Test
    fun `a worker that keeps writing after the wipe cannot bring back the database or the key`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        val target = container(vault, root, fileDatabase())
        val deadline = System.nanoTime() + 3_000_000_000L
        val writer = thread {
            var index = 0
            while (System.nanoTime() < deadline) {
                runCatching { vault.withOpenSession { target.items.create(ItemContent.Note(title = "late $index", body = "y")) } }
                index++
            }
        }
        Thread.sleep(50)
        val report = wipeWithin(target)
        writer.join()
        assertFalse(vault.keyMaterialRemains(), "$report")
        assertFalse(vault.databaseFilesRemain(), "a late writer must not recreate database files: $report")
        assertFalse(anyFileContains(root, "late "), "no plaintext of a late record may remain on disk")
        assertEquals(!vault.databaseFilesRemain(), report.databaseFilesRemoved, "$report")
    }

    @Test
    fun `wiping with Tor not started destroys everything and reports success`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        plantOnionIdentity(root)
        val report = wipeWithin(container(vault, root))
        assertTrue(report.succeeded, "a clean wipe must report success: $report")
        assertTrue(report.keyMaterialInaccessible && report.keyMaterialRemoved && report.biometricCleared && report.identityDestroyed)
        assertTrue(report.workersStopped && report.databaseCleared && report.databaseFilesRemoved)
        assertCleanAfterWipe(root, vault, report)
    }

    @Test
    fun `wiping with Tor running stops it and destroys everything`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        plantOnionIdentity(root)
        val target = container(vault, root)
        val running = PromptTransport()
        target.transports.registerAll(listOf(running))
        val report = wipeWithin(target)
        assertTrue(running.stopped, "the running transport must be stopped")
        assertTrue(report.succeeded, "$report")
        assertCleanAfterWipe(root, vault, report)
    }

    @Test
    fun `a transport that recreates the onion identity while stopping cannot leave it behind`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        plantOnionIdentity(root)
        val target = container(vault, root)
        val late = StuckTransport(onStop = { plantOnionIdentity(root) })
        late.release.complete(Unit)
        target.transports.registerAll(listOf(late))
        val report = wipeWithin(target)
        assertTrue(report.identityDestroyed, "$report")
        assertFalse(File(root, "tor/onion.key").exists(), "an identity written while stopping must still be destroyed")
    }

    @Test
    fun `the key is destroyed before a large database is processed`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        val target = container(vault, root, fileDatabase())
        vault.withOpenSession {
            repeat(400) { index ->
                target.items.create(ItemContent.Note(title = "synthetic $index", body = "x".repeat(64 * 1024)))
            }
        }
        assertTrue(File(root, "wault.db").length() > 20L * 1024 * 1024, "the synthetic database must be large")
        val watch = KeyWatch(File(root, "wault.vault"))
        val report = wipeWithin(target)
        val keyMillis = watch.millisUntilGone(keyLimitMillis)
        assertTrue(keyMillis in 0 until keyLimitMillis, "key destruction took $keyMillis ms with a large database")
        recordTiming("large-database", keyMillis, report)
        assertTrue(watch.databaseStillPresentWhenKeyWentAway(), "the key must go before the database is touched")
        assertTrue(report.keyMaterialMillis <= report.totalMillis && report.keyMaterialMillis < keyLimitMillis, "$report")
        assertTrue(report.succeeded, "$report")
        assertFalse(vault.databaseFilesRemain(), "the database files must be removed after the connection is closed")
    }

    @Test
    fun `an open database transaction does not delay key destruction and is not cut from under it`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        val target = container(vault, root, fileDatabase())
        vault.withOpenSession { target.items.create(ItemContent.Note(title = "synthetic", body = "held")) }
        val inside = CountDownLatch(1)
        val holder = thread {
            target.db.waultDbQueries.transaction {
                target.db.waultDbQueries.wipeFolders()
                inside.countDown()
                Thread.sleep(5_000)
            }
        }
        assertTrue(inside.await(10, TimeUnit.SECONDS))
        val watch = KeyWatch(File(root, "wault.vault"))
        val report = wipeWithin(target)
        holder.join()
        val keyMillis = watch.millisUntilGone(keyLimitMillis)
        recordTiming("open-transaction", keyMillis, report)
        assertTrue(keyMillis in 0 until keyLimitMillis, "an open transaction delayed key destruction to $keyMillis ms")
        assertTrue(report.databaseCleared, "rows must be cleared once the transaction ends: $report")
        assertTrue(report.succeeded, "$report")
    }

    @Test
    fun `wiping during active sync work leaves no key and no readable records`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        val target = container(vault, root, fileDatabase())
        val writer = thread {
            repeat(2_000) { index ->
                runCatching { vault.withOpenSession { target.items.create(ItemContent.Note(title = "racing $index", body = "y")) } }
            }
        }
        Thread.sleep(50)
        val report = wipeWithin(target)
        writer.join()
        assertFalse(vault.keyMaterialRemains(), "a racing writer must not recreate the key: $report")
        assertFalse(anyFileContains(root, "racing"), "no plaintext of a racing record may remain on disk")
    }

    @Test
    fun `a locked vault is wiped the same way`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        vault.lock()
        plantOnionIdentity(root)
        val report = wipeWithin(container(vault, root))
        assertTrue(report.succeeded, "$report")
        assertCleanAfterWipe(root, vault, report)
    }

    @Test
    fun `the duress password destroys the key within three seconds and returns the duress outcome`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        vault.setDuressPassword(duressPassword)
        vault.lock()
        plantOnionIdentity(root)
        val target = container(vault, root)
        val stuck = StuckTransport()
        target.transports.registerAll(listOf(stuck))
        val watch = KeyWatch(File(root, "wault.vault"))
        val outcome = background.async {
            run {
                target.unlockAttempt.run(
                    allowed = { true },
                    unlock = { vault.unlock(duressPassword) },
                    relock = { vault.lock() },
                    wipe = { target.wipeAllData() }
                )
            }
        }
        val keyMillis = watch.millisUntilGone(keyLimitMillis + 2_000)
        recordTiming("duress", keyMillis, null)
        assertTrue(keyMillis in 0 until keyLimitMillis, "the duress wipe left the key readable for $keyMillis ms")
        assertEquals(UnlockOutcome.Duress, runBlocking { withTimeout(20_000) { outcome.await() } })
        assertFalse(vault.keyMaterialRemains())
        assertFalse(File(root, "tor/onion.key").exists())
    }

    @Test
    fun `a key file that cannot be removed is overwritten and reported as a failure`() {
        val root = newRoot()
        val vault = vaultIn(root) { file -> if (file.name == "wault.vault" || file.name.startsWith(".wault-meta-")) false else file.delete() }
        vault.setup(password)
        val wrapped = wrappedKeyOf(root)
        val report = wipeWithin(container(vault, root))
        assertFalse(report.keyMaterialRemoved, "$report")
        assertTrue(report.keyMaterialInaccessible, "the remaining file must no longer hold the key: $report")
        assertFalse(report.succeeded, "a key file that is still present must not be reported as a successful wipe: $report")
        assertFalse(anyFileContains(root, wrapped), "the wrapped data key must not survive anywhere on disk")
        assertFalse(vault.isInitialized(), "a vault whose key is gone must not offer the unlock screen")
    }

    @Test
    fun `a biometric clean-up failure is reported and does not stop key destruction`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        val report = wipeWithin(container(vault, root, hooks = hooksFor(root, clearBiometric = { false })))
        assertFalse(report.biometricCleared, "$report")
        assertFalse(report.succeeded, "$report")
        assertFalse(vault.keyMaterialRemains(), "$report")
    }

    @Test
    fun `an onion identity failure is reported and does not stop key destruction`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        val report = wipeWithin(
            container(vault, root, hooks = hooksFor(root, destroyIdentity = { error("synthetic identity failure") }))
        )
        assertFalse(report.identityDestroyed, "$report")
        assertFalse(report.succeeded, "$report")
        assertTrue(report.keyMaterialInaccessible && report.keyMaterialRemoved, "$report")
        assertFalse(vault.keyMaterialRemains())
    }

    @Test
    fun `a database clean-up failure is reported and does not stop key destruction`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        var created: SqlDriver? = null
        val failing = object : DriverFactory {
            override fun create(path: String): SqlDriver =
                JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { WaultDb.Schema.create(it); created = it }
        }
        val target = container(vault, root, failing)
        created!!.close()
        val report = wipeWithin(target)
        assertFalse(report.databaseCleared, "$report")
        assertFalse(report.succeeded, "$report")
        assertFalse(vault.keyMaterialRemains(), "$report")
    }

    @Test
    fun `repeated and concurrent wipes are safe and agree on the result`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        plantOnionIdentity(root)
        val target = container(vault, root)
        val reports = runBlocking {
            withTimeout(wipeLimitMillis) { (1..4).map { background.async { target.wipeAllData() } }.awaitAll() }
        }
        val again = wipeWithin(target)
        (reports + again).forEach { assertTrue(it.keyMaterialInaccessible && it.keyMaterialRemoved, "$it") }
        assertCleanAfterWipe(root, vault, again)
    }

    @Test
    fun `a wipe interrupted after the key was moved aside finishes on the next start`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        val first = container(vault, root, fileDatabase())
        vault.withOpenSession { first.items.create(ItemContent.Login(title = "Synthetic bank", password = "synthetic-secret")) }
        runBlocking { first.close() }
        File(root, "wault.vault").renameTo(File(root, ".wault-meta-interrupted.tmp"))

        val reopened = vaultIn(root)
        val second = container(reopened, root, fileDatabase())
        assertFalse(reopened.keyMaterialRemains(), "a key copy left by an interrupted wipe must be removed on start")
        assertFalse(reopened.isInitialized())
        assertEquals(UnlockOutcome.NotInitialized, reopened.unlock(password))
        assertEquals(0L, countRows(second, "Item"), "records of an interrupted wipe must be purged before a new vault is created")
        reopened.setup("a brand new synthetic password")
        second.items.load()
        assertTrue(second.items.items.value.isEmpty())
    }

    @Test
    fun `a key file zeroed in place by an interrupted wipe is treated as wiped on the next start`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        val keyFile = File(root, "wault.vault")
        keyFile.writeBytes(ByteArray(keyFile.length().toInt()))
        val reopened = vaultIn(root)
        container(reopened, root)
        assertFalse(reopened.isInitialized(), "a zeroed key file must not leave the user on an unlock screen that can never open")
        assertFalse(reopened.keyMaterialRemains(), "the zeroed key file must be discarded on start")
        assertEquals(UnlockOutcome.NotInitialized, reopened.unlock(password))
        reopened.setup("a brand new synthetic password")
        assertTrue(reopened.isInitialized())
    }

    @Test
    fun `a staged pairing left without a vault is discarded on start`() {
        val root = newRoot()
        File(root, "wault.pairing.pending").writeText("{\"synthetic\":true}")
        val reopened = vaultIn(root)
        container(reopened, root, fileDatabase())
        assertFalse(reopened.keyMaterialRemains(), "a staged pairing without a vault is residue of a wipe")
    }

    @Test
    fun `writers that outlive the wipe cannot recreate the key file`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        wipeWithin(container(vault, root))
        runCatching { vault.setAutoLockSeconds(60) }
        runCatching { vault.completeRotation() }
        runCatching { vault.clearDuressPassword() }
        runCatching { vault.unlock(password) }
        assertFalse(vault.keyMaterialRemains(), "no writer may bring the wiped key back")
    }

    @Test
    fun `a clean vault can be created after a wipe`() {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        val first = container(vault, root, fileDatabase())
        vault.withOpenSession { first.items.create(ItemContent.Login(title = "Synthetic old", password = "old")) }
        wipeWithin(first)
        vault.setup("a brand new synthetic password")
        val second = container(vault, root, fileDatabase())
        vault.withOpenSession { second.items.create(ItemContent.Login(title = "Synthetic new", password = "new")) }
        second.items.load()
        assertEquals(listOf("Synthetic new"), second.items.items.value.map { it.title })
    }

    private fun countRows(target: AppContainer, table: String): Long {
        val field = AppContainer::class.java.getDeclaredField("driver").apply { isAccessible = true }
        val driver = field.get(target) as SqlDriver
        return driver.executeQuery(null, "SELECT COUNT(*) FROM $table", { cursor ->
            cursor.next()
            QueryResult.Value(cursor.getLong(0)!!)
        }, 0).value
    }
}
