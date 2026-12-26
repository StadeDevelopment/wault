package net.wault

import kotlinx.coroutines.runBlocking
import net.wault.crypto.KdfParams
import net.wault.crypto.platformCrypto
import net.wault.db.ClosingSqliteDriver
import net.wault.db.DriverFactory
import net.wault.db.WaultDb
import net.wault.item.ItemContent
import net.wault.security.FileVault
import net.wault.security.UnlockOutcome
import net.wault.security.WipeHooks
import java.io.File
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

private const val PASSWORD = "synthetic master password"

class LostKeyFileTest {

    private val root = Files.createTempDirectory("wault-lost-key").toFile()
    private val keyFile = File(root, "wault.vault")
    private val biometricCleared = AtomicInteger()

    @AfterTest
    fun tearDown() {
        root.deleteRecursively()
    }

    private val database = object : DriverFactory {
        override fun create(path: String) = run {
            val fresh = !File(path).exists()
            ClosingSqliteDriver("jdbc:sqlite:$path").also { if (fresh) WaultDb.Schema.create(it) }
        }
    }

    private fun vault() = FileVault(root, platformCrypto(), KdfParams(memoryKib = 1024, iterations = 1, parallelism = 1))

    private fun open(vault: FileVault = vault()) =
        AppContainer(database, vault, wipeHooks = WipeHooks({ biometricCleared.incrementAndGet(); true }, {}))

    private fun createVaultWithRecord(): ByteArray {
        val vault = vault()
        vault.setup(PASSWORD)
        val container = open(vault)
        vault.withOpenSession {
            val folder = container.folders.create("Folder")
            container.items.create(ItemContent.Note(title = "kept"), folderId = folder.id)
        }
        runBlocking { container.close() }
        return keyFile.readBytes()
    }

    private fun assertOpens(container: AppContainer) {
        assertEquals(UnlockOutcome.Success, container.vault.unlock(PASSWORD))
        container.items.load()
        container.folders.load()
        assertEquals(listOf("kept"), container.items.items.value.map { it.title })
        assertEquals(listOf("Folder"), container.folders.folders.value.map { it.name })
    }

    @Test
    fun `starting without a readable key file changes nothing`() {
        val good = createVaultWithRecord()
        for (damage in listOf(null, ByteArray(0), ByteArray(good.size), "{\"version\":1".encodeToByteArray())) {
            if (damage == null) keyFile.delete() else keyFile.writeBytes(damage)
            repeat(2) {
                val container = open()
                assertEquals(UnlockOutcome.NotInitialized, container.vault.unlock(PASSWORD))
                runBlocking { container.close() }
            }
            assertEquals(0, biometricCleared.get())
            keyFile.writeBytes(good)
            val restored = open()
            assertFalse(restored.keyFileLost)
            assertOpens(restored)
            runBlocking { restored.close() }
        }
    }

    @Test
    fun `a new vault after a lost key file keeps a copy of the old records`() {
        val good = createVaultWithRecord()
        keyFile.delete()
        val container = open()
        assertTrue(container.keyFileLost)
        assertNotNull(runBlocking { container.setupVault("synthetic second password") })
        assertFalse(container.keyFileLost)
        container.items.load()
        assertEquals(emptyList(), container.items.items.value)
        runBlocking { container.close() }

        val kept = root.listFiles()!!.filter { it.name.startsWith("wault-kept-") && it.name.endsWith(".db") }.single()
        val other = Files.createTempDirectory(root.toPath(), "restored").toFile()
        kept.copyTo(File(other, "wault.db"))
        File(kept.path + "-wal").takeIf { it.exists() }?.copyTo(File(other, "wault.db-wal"))
        File(other, "wault.vault").writeBytes(good)
        val restored = AppContainer(
            database, FileVault(other, platformCrypto(), KdfParams(1024, 1, 1)), wipeHooks = WipeHooks({ true }, {})
        )
        assertOpens(restored)
        runBlocking { restored.close() }
    }

    @Test
    fun `wiping also removes a kept copy`() {
        createVaultWithRecord()
        keyFile.delete()
        val container = open()
        runBlocking { container.setupVault("synthetic second password") }
        assertTrue(runBlocking { container.wipeAllData() }.succeeded)
        assertEquals(emptyList(), root.list()!!.toList())
    }

    @Test
    fun `an empty first start still cleans up`() {
        val container = open()
        assertFalse(container.keyFileLost)
        assertEquals(1, biometricCleared.get())
        runBlocking { container.close() }
    }

    @Test
    fun `changing or resetting the master password forgets the stored one`() {
        val vault = vault()
        val recoveryKey = vault.setup(PASSWORD).recoveryKey
        val container = open(vault)
        container.secrets.setBiometricEnabled(true)
        assertEquals(false, runBlocking { container.changeMasterPassword("not the password", "synthetic second password") })
        assertTrue(container.secrets.isBiometricEnabled())
        assertEquals(true, runBlocking { container.changeMasterPassword(PASSWORD, "synthetic second password") })
        assertFalse(container.secrets.isBiometricEnabled())
        assertEquals(1, biometricCleared.get())

        vault.lock()
        vault.unlockWithRecoveryKey(recoveryKey)
        container.secrets.setBiometricEnabled(true)
        assertEquals(true, runBlocking { container.resetMasterPassword("synthetic third password") })
        assertFalse(container.secrets.isBiometricEnabled())
        assertEquals(2, biometricCleared.get())
        runBlocking { container.close() }
    }
}
