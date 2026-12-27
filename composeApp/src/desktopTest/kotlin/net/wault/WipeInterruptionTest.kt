package net.wault

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import net.wault.crypto.KdfParams
import net.wault.crypto.platformCrypto
import net.wault.db.ClosingSqliteDriver
import net.wault.db.DriverFactory
import net.wault.db.WaultDb
import net.wault.item.ItemContent
import net.wault.security.FileVault
import net.wault.security.UnlockOutcome
import net.wault.security.WipeHooks
import net.wault.testing.JvmTestLauncher
import net.wault.transport.Connection
import net.wault.transport.TransportInfo
import net.wault.transport.TransportPlugin
import net.wault.transport.TransportType
import net.wault.transport.tor.destroyOnionIdentity
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.runBlocking
import java.io.File
import java.nio.file.Files
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

private val interruptionKdf = KdfParams(memoryKib = 1024, iterations = 1, parallelism = 1)
private const val BIOMETRIC_STAND_IN = "synthetic-biometric.secret"
private const val KEY_COPY_PREFIX = ".wault-meta-"
private const val ACCESS_STAGE = "key-file-access-"

private fun interruptionDatabase() = object : DriverFactory {
    override fun create(path: String): SqlDriver {
        val fresh = !File(path).exists()
        return ClosingSqliteDriver("jdbc:sqlite:$path").also { if (fresh) WaultDb.Schema.create(it) }
    }
}

private fun clearBiometricStandIn(root: File): Boolean {
    File(root, BIOMETRIC_STAND_IN).delete()
    return !File(root, BIOMETRIC_STAND_IN).exists()
}

object WipeInterruptionChild {
    @JvmStatic
    fun main(args: Array<String>) {
        JvmTestLauncher.exitWithParent()
        val root = File(args[0])
        val stage = args[1]
        val markers = File(args[2])
        fun halt(): Nothing {
            File(markers, "reached-$stage").createNewFile()
            while (true) Thread.sleep(60_000)
        }
        if (stage.startsWith(ACCESS_STAGE)) haltBeforeKeyFileAccess(root, stage.removePrefix(ACCESS_STAGE).toInt(), ::halt)
        val vault = FileVault(root, platformCrypto(), interruptionKdf, deleteFile = { file ->
            if (stage == "before-delete" && file.name.startsWith(KEY_COPY_PREFIX)) halt()
            file.delete()
        })
        val hooks = WipeHooks(
            clearBiometric = {
                if (stage == "before-biometric") halt()
                clearBiometricStandIn(root)
            },
            destroyIdentity = { destroyOnionIdentity(root) }
        )
        val container = AppContainer(interruptionDatabase(), vault, wipeHooks = hooks)
        if (stage == "before-workers-stop") container.transports.registerAll(listOf(HaltingTransport(::halt)))
        runBlocking { container.wipeAllData() }
        File(markers, "finished").createNewFile()
    }

    @Suppress("DEPRECATION", "removal")
    private fun haltBeforeKeyFileAccess(root: File, target: Int, halt: () -> Nothing) {
        val keyFileRoot = root.canonicalFile
        val accesses = java.util.concurrent.atomic.AtomicInteger()
        fun isKeyFile(path: String): Boolean {
            val file = File(path).absoluteFile
            val name = file.name
            return file.parentFile?.canonicalFile == keyFileRoot &&
                (name == "wault.vault" || name == "wault.pairing.pending" || name.startsWith(KEY_COPY_PREFIX))
        }
        System.setSecurityManager(object : SecurityManager() {
            override fun checkPermission(perm: java.security.Permission) = Unit
            override fun checkPermission(perm: java.security.Permission, context: Any?) = Unit
            override fun checkWrite(file: String) = observe(file)
            override fun checkDelete(file: String) = observe(file)
            private fun observe(file: String) {
                if (isKeyFile(file) && accesses.incrementAndGet() == target) halt()
            }
        })
    }

    private class HaltingTransport(private val halt: () -> Nothing) : TransportPlugin {
        override val type = TransportType.TOR
        override val info: StateFlow<TransportInfo> = MutableStateFlow(TransportInfo(TransportType.TOR, "halting", available = true, running = true))
        override suspend fun start(handler: suspend (Connection) -> Unit) = Unit
        override suspend fun stop() {
            halt()
        }
        override suspend fun connect(address: String): Connection? = null
        override fun selfAddress(): String? = null
    }
}

class WipeInterruptionTest {

    private val password = "synthetic master password"
    private val roots = mutableListOf<File>()

    @AfterTest
    fun tearDown() {
        roots.forEach { it.deleteRecursively() }
    }

    private fun newRoot(): File = Files.createTempDirectory("wault-wipe-interruption").toFile().also { roots.add(it) }

    private fun vaultIn(root: File, deleteFile: (File) -> Boolean = { it.delete() }) =
        FileVault(rootDir = root, crypto = platformCrypto(), kdfParams = interruptionKdf, deleteFile = deleteFile)

    private fun hooksFor(root: File) = WipeHooks(clearBiometric = { clearBiometricStandIn(root) }, destroyIdentity = { destroyOnionIdentity(root) })

    private fun preparedVault(): Pair<File, String> {
        val root = newRoot()
        val vault = vaultIn(root)
        vault.setup(password)
        val container = AppContainer(interruptionDatabase(), vault, wipeHooks = hooksFor(root))
        vault.withOpenSession { container.items.create(ItemContent.Login(title = "Synthetic bank", password = "synthetic-secret")) }
        runBlocking { container.close() }
        File(root, "tor").mkdirs()
        File(root, "tor/onion.key").writeText("ED25519-V3:" + "s".repeat(86) + "==")
        File(root, BIOMETRIC_STAND_IN).writeText("synthetic biometric unlock material")
        val wrapped = Regex("\"wrappedDek\":\\{[^}]*\\}").find(File(root, "wault.vault").readText())!!.value
        return root to wrapped
    }

    private fun killDuring(root: File, stage: String) {
        assertTrue(killIfReached(root, stage), "the wipe never reached $stage")
    }

    private fun killIfReached(root: File, stage: String): Boolean {
        val markers = newRoot()
        val java = File(System.getProperty("java.home"), if (JvmTestLauncher.isWindows) "bin/java.exe" else "bin/java").absolutePath
        val before = JvmTestLauncher.descendants()
        val child = ProcessBuilder(java, "-Djava.security.manager=allow", "-cp", System.getProperty("java.class.path"),
            WipeInterruptionChild::class.java.name, root.absolutePath, stage, markers.absolutePath)
            .redirectErrorStream(true)
            .redirectOutput(File(markers, "child.log"))
            .start()
        val reached = File(markers, "reached-$stage")
        val finished = File(markers, "finished")
        try {
            val deadline = System.currentTimeMillis() + 60_000
            while (!reached.exists() && !finished.exists() && child.isAlive && System.currentTimeMillis() < deadline) Thread.sleep(20)
            assertTrue(reached.exists() || finished.exists(), "the wipe neither reached $stage nor finished: ${File(markers, "child.log").readText().take(2_000)}")
        } finally {
            child.destroyForcibly()
            assertTrue(child.waitFor(30, TimeUnit.SECONDS), "the interrupted wipe process must be gone")
        }
        assertTrue(JvmTestLauncher.leakedSince(before).isEmpty())
        if (!reached.exists()) return false
        assertFalse(finished.exists(), "the wipe must have been cut short at $stage")
        return true
    }

    private fun countRows(target: AppContainer, table: String): Long {
        val field = AppContainer::class.java.getDeclaredField("driver").apply { isAccessible = true }
        val driver = field.get(target) as SqlDriver
        return driver.executeQuery(null, "SELECT COUNT(*) FROM $table", { cursor ->
            cursor.next()
            QueryResult.Value(cursor.getLong(0)!!)
        }, 0).value
    }

    private fun anyFileContains(root: File, needle: String): Boolean =
        root.walkTopDown().filter { it.isFile }.any { file ->
            runCatching { file.readBytes().toString(Charsets.ISO_8859_1).contains(needle) }.getOrDefault(false)
        }

    private fun assertFinishedOnNextStart(root: File, wrapped: String, stage: String) {
        val reopened = vaultIn(root)
        val restarted = AppContainer(interruptionDatabase(), reopened, wipeHooks = hooksFor(root))
        assertFalse(reopened.keyMaterialRemains(), "$stage: no copy of the key file may survive the next start")
        assertFalse(anyFileContains(root, wrapped), "$stage: the wrapped data key must not be readable anywhere")
        assertFalse(reopened.isInitialized(), "$stage: the vault must look wiped")
        assertEquals(UnlockOutcome.NotInitialized, reopened.unlock(password), "$stage: the old password must open nothing")
        assertEquals(0L, countRows(restarted, "Item"), "$stage: records must be purged on the next start")
        assertFalse(File(root, BIOMETRIC_STAND_IN).exists(), "$stage: biometric unlock material must be removed on the next start")
        assertFalse(File(root, "tor/onion.key").exists(), "$stage: the onion identity must not carry over into a new vault")
        reopened.setup("a brand new synthetic password")
        assertTrue(reopened.isInitialized())
    }

    @Test
    fun `a process killed after the key was renamed aside and before it was overwritten finishes on the next start`() {
        val (root, wrapped) = preparedVault()
        val aside = File(root, KEY_COPY_PREFIX + "wipe-synthetic.tmp")
        assertTrue(File(root, "wault.vault").renameTo(aside))
        assertEquals(UnlockOutcome.NotInitialized, vaultIn(root).unlock(password), "a renamed key copy must never be used to unlock")
        assertFinishedOnNextStart(root, wrapped, "after-rename")
    }

    @Test
    fun `a process killed while the renamed key was being overwritten finishes on the next start`() {
        val (root, wrapped) = preparedVault()
        val aside = File(root, KEY_COPY_PREFIX + "wipe-synthetic.tmp")
        assertTrue(File(root, "wault.vault").renameTo(aside))
        val bytes = aside.readBytes()
        val zeroed = bytes.size / 3
        java.io.RandomAccessFile(aside, "rw").use { it.write(ByteArray(zeroed)) }
        assertFalse(aside.readBytes().all { it == 0.toByte() })
        assertEquals(UnlockOutcome.NotInitialized, vaultIn(root).unlock(password), "a half-overwritten key copy must never be used to unlock")
        assertFinishedOnNextStart(root, wrapped, "during-overwrite")
    }

    @Test
    fun `a process killed after the overwrite and before the delete finishes on the next start`() {
        val (root, wrapped) = preparedVault()
        killDuring(root, "before-delete")
        assertFalse(File(root, "wault.vault").exists())
        assertTrue(root.listFiles().orEmpty().any { it.name.startsWith(KEY_COPY_PREFIX) }, "the kill must leave the overwritten copy behind")
        assertFalse(anyFileContains(root, wrapped), "the overwritten copy must already be unreadable when the process dies")
        assertFinishedOnNextStart(root, wrapped, "before-delete")
    }

    @Test
    fun `a process killed after the key was destroyed and before biometric and identity clean-up finishes on the next start`() {
        val (root, wrapped) = preparedVault()
        killDuring(root, "before-biometric")
        assertTrue(File(root, BIOMETRIC_STAND_IN).exists(), "the kill must leave biometric material behind")
        assertTrue(File(root, "tor/onion.key").exists(), "the kill must leave the onion identity behind")
        assertFinishedOnNextStart(root, wrapped, "before-biometric")
    }

    @Test
    fun `a process killed after the key was destroyed and before the workers stopped finishes on the next start`() {
        val (root, wrapped) = preparedVault()
        killDuring(root, "before-workers-stop")
        assertFalse(File(root, "wault.vault").exists())
        assertFinishedOnNextStart(root, wrapped, "before-workers-stop")
    }

    @Test
    fun `a process killed before any key file access leaves either the untouched vault or no key material before the next start`() {
        var killPoints = 0
        var access = 1
        while (true) {
            val (root, wrapped) = preparedVault()
            if (!killIfReached(root, ACCESS_STAGE + access)) break
            killPoints++
            val original = File(root, "wault.vault")
            val untouched = original.isFile && original.readText().contains(wrapped)
            if (untouched) {
                assertFalse(root.walkTopDown().filter { it.isFile && it != original }
                    .any { runCatching { it.readBytes().toString(Charsets.ISO_8859_1).contains(wrapped) }.getOrDefault(false) },
                    "access $access: the wrapped data key must not exist outside the untouched vault file")
                assertEquals(UnlockOutcome.Success, vaultIn(root).unlock(password), "access $access: a wipe that never began must leave the vault usable")
            } else {
                assertFalse(anyFileContains(root, wrapped), "access $access: the wrapped data key survives on disk before the next start")
                assertFinishedOnNextStart(root, wrapped, "access $access")
            }
            access++
        }
        println("WIPE_KILL_POINTS key-file-accesses=$killPoints")
        assertTrue(killPoints >= 3, "the wipe touched the key files only $killPoints times")
    }

    @Test
    fun `each wipe stage is timed on its own`() {
        val root = newRoot()
        val stamps = ConcurrentHashMap<String, Long>()
        val origin = java.util.concurrent.atomic.AtomicLong(System.nanoTime())
        fun stamp(name: String) {
            stamps.putIfAbsent(name, (System.nanoTime() - origin.get()) / 1_000_000)
        }
        val keyFile = File(root, "wault.vault")
        lateinit var target: AppContainer
        fun observe() {
            val gone = !keyFile.exists()
            if (target.isClosed) stamp("blocked")
            if (gone) stamp("originalGone")
        }
        val vault = vaultIn(root, deleteFile = { file ->
            if (file.name.startsWith(KEY_COPY_PREFIX)) {
                observe()
                stamp("overwritten")
            }
            file.delete()
        })
        vault.setup(password)
        File(root, "tor").mkdirs()
        File(root, "tor/onion.key").writeText("ED25519-V3:" + "s".repeat(86) + "==")
        File(root, BIOMETRIC_STAND_IN).writeText("synthetic biometric unlock material")
        target = AppContainer(interruptionDatabase(), vault, wipeHooks = WipeHooks(
            clearBiometric = { clearBiometricStandIn(root).also { stamp("biometric") } },
            destroyIdentity = {
                destroyOnionIdentity(root)
                if (!File(root, "tor/onion.key").exists()) stamp("identity")
            }
        ))
        val watcher = thread(isDaemon = true) {
            while (!stamps.containsKey("originalGone") && !Thread.currentThread().isInterrupted) {
                observe()
                Thread.yield()
            }
        }
        origin.set(System.nanoTime())
        stamps.clear()
        stamp("decision")
        val report = runBlocking { target.wipeAllData() }
        watcher.join(5_000)
        watcher.interrupt()
        val unreadable = report.keyMaterialMillis
        println("WIPE_STAGES decision=${stamps["decision"]} blocked=${stamps["blocked"]} originalGone=${stamps["originalGone"]} " +
            "overwritten=${stamps["overwritten"]} unreadable=$unreadable biometric=${stamps["biometric"]} identity=${stamps["identity"]} " +
            "total=${report.totalMillis} complete=${report.succeeded}")
        assertTrue(report.succeeded, "$report")
        listOf("blocked", "originalGone", "overwritten", "biometric", "identity").forEach { assertTrue(stamps.containsKey(it), "stage $it was never observed") }
        assertTrue(stamps.getValue("blocked") <= stamps.getValue("originalGone"))
        assertTrue(stamps.getValue("originalGone") <= stamps.getValue("overwritten"))
        assertTrue(stamps.getValue("overwritten") < 3_000, "the renamed key stayed unoverwritten for ${stamps["overwritten"]} ms")
        assertTrue(unreadable < 3_000, "the key stayed readable for $unreadable ms")
        assertTrue(stamps.getValue("biometric") >= stamps.getValue("overwritten"))
        assertTrue(stamps.getValue("identity") >= stamps.getValue("overwritten"))
    }
}
