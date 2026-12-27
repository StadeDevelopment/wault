package net.wault

import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import net.wault.crypto.KdfParams
import net.wault.crypto.platformCrypto
import net.wault.db.ClosingSqliteDriver
import net.wault.db.DriverFactory
import net.wault.db.WaultDb
import net.wault.item.ItemContent
import net.wault.security.FileVault
import net.wault.security.UnlockOutcome
import net.wault.security.VaultLockedException
import net.wault.security.WipeHooks
import net.wault.sync.PairingCodeRelay
import net.wault.sync.PairingOutcome
import net.wault.sync.connectedPipes
import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

private const val MASTER = "synthetic master password"

class RecoveryKeyOnJoinTest {

    private val roots = mutableListOf<File>()
    private val opened = mutableListOf<AppContainer>()

    @AfterTest
    fun tearDown() {
        opened.forEach { container -> runCatching { runBlocking { container.close() } } }
        roots.forEach { it.deleteRecursively() }
    }

    private val database = object : DriverFactory {
        override fun create(path: String) = run {
            val fresh = !File(path).exists()
            ClosingSqliteDriver("jdbc:sqlite:$path").also { if (fresh) WaultDb.Schema.create(it) }
        }
    }

    private fun newRoot(): File = Files.createTempDirectory("wault-join").toFile().also { roots.add(it) }

    private fun vaultIn(root: File) =
        FileVault(root, platformCrypto(), KdfParams(memoryKib = 1024, iterations = 1, parallelism = 1))

    private fun open(root: File) =
        AppContainer(database, vaultIn(root), wipeHooks = WipeHooks({ true }, {})).also { opened.add(it) }

    private fun reopen(container: AppContainer, root: File): AppContainer {
        runBlocking { container.close() }
        return open(root)
    }

    private fun opens(root: File, recoveryKey: String): Boolean =
        vaultIn(root).unlockWithRecoveryKey(recoveryKey) == UnlockOutcome.Success

    private suspend fun pair(host: AppContainer, joiner: AppContainer, approves: Boolean = true): List<PairingOutcome> {
        val hostOffer = host.pairing.createOffer(host.vault.vaultId()!!, host.devices.localDevice(), null, "lan://127.0.0.1:1")
        val joinerOffer = joiner.pairing.createOffer(hostOffer.vaultId, joiner.devices.localDevice(), null, null)
        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        return coroutineScope {
            listOf(
                async {
                    host.pairingProtocol.host(hostPipe, hostOffer, enterJoinerCode = relay.hostEntersShownCode)
                        .also { hostPipe.close() }
                },
                async {
                    joiner.pairingProtocol.join(joinerPipe, hostOffer, joinerOffer, MASTER, relay.joinerDecides(approves)).also { joinerPipe.close() }
                }
            ).awaitAll()
        }
    }

    @Test
    fun `backing out of pairing offers a recovery key that opens the vault`() = runBlocking {
        val root = newRoot()
        val container = open(root)
        val dropped = assertNotNull(container.setupVault(MASTER)).recoveryKey

        val key = assertNotNull(container.pendingRecoveryKey())

        assertNotEquals(dropped, key)
        assertTrue(opens(root, key))
        assertFalse(opens(root, dropped))
        assertEquals(UnlockOutcome.Success, vaultIn(root).unlock(MASTER))
        container.recoveryKeyShown()
        assertNull(container.pendingRecoveryKey())
        assertTrue(opens(root, key))
    }

    @Test
    fun `a vault joined by pairing offers a recovery key that opens the shared records`() = runBlocking {
        val hostRoot = newRoot()
        val host = open(hostRoot)
        assertNotNull(host.setupVault(MASTER + " of the host"))
        host.items.load()
        host.items.create(ItemContent.Note(title = "shared"))
        val hostDataKey = host.vault.withDataKey { it.copyOf() }
        val root = newRoot()
        val joiner = open(root)
        val dropped = assertNotNull(joiner.setupVault(MASTER)).recoveryKey

        val outcomes = pair(host, joiner)

        assertTrue(outcomes.all { it is PairingOutcome.Paired }, "outcomes were $outcomes")
        assertTrue(opens(root, dropped), "the joined vault keeps the key that nobody was shown")
        val key = assertNotNull(joiner.pendingRecoveryKey())
        assertFalse(opens(root, dropped))
        val recovered = vaultIn(root)
        assertEquals(UnlockOutcome.Success, recovered.unlockWithRecoveryKey(key))
        assertTrue(hostDataKey.contentEquals(recovered.withDataKey { it.copyOf() }))
        recovered.lock()
        assertEquals(1, joiner.devices.peers().size)
        joiner.recoveryKeyShown()
        assertNull(joiner.pendingRecoveryKey())
    }

    @Test
    fun `an app killed while pairing offers the recovery key at the next unlock`() = runBlocking {
        val root = newRoot()
        val first = open(root)
        val dropped = assertNotNull(first.setupVault(MASTER)).recoveryKey

        var reopened = reopen(first, root)
        assertEquals(UnlockOutcome.Success, reopened.vault.unlock(MASTER))
        val unseen = assertNotNull(reopened.pendingRecoveryKey())

        reopened = reopen(reopened, root)
        assertEquals(UnlockOutcome.Success, reopened.vault.unlock(MASTER))
        val key = assertNotNull(reopened.pendingRecoveryKey())
        reopened.recoveryKeyShown()

        assertFalse(opens(root, dropped))
        assertFalse(opens(root, unseen))
        assertTrue(opens(root, key))
        reopened = reopen(reopened, root)
        assertEquals(UnlockOutcome.Success, reopened.vault.unlock(MASTER))
        assertNull(reopened.pendingRecoveryKey())
    }

    @Test
    fun `a declined pairing still offers the recovery key`() = runBlocking {
        val host = open(newRoot())
        assertNotNull(host.setupVault(MASTER + " of the host"))
        val root = newRoot()
        val joiner = open(root)
        assertNotNull(joiner.setupVault(MASTER))

        val outcomes = pair(host, joiner, approves = false)

        assertFalse(outcomes.any { it is PairingOutcome.Paired }, "outcomes were $outcomes")
        assertTrue(opens(root, assertNotNull(joiner.pendingRecoveryKey())))
    }

    @Test
    fun `the recovery key is never written to disk`() = runBlocking {
        val root = newRoot()
        val container = open(root)
        val dropped = assertNotNull(container.setupVault(MASTER)).recoveryKey
        val key = assertNotNull(container.pendingRecoveryKey())
        container.close()

        val files = root.walk().filter { it.isFile }.toList()
        assertTrue(files.isNotEmpty())
        for (file in files) {
            val text = file.readBytes().toString(Charsets.ISO_8859_1).uppercase()
            for (secret in listOf(dropped, key).flatMap { listOf(it, it.replace("-", "")) }) {
                assertFalse(text.contains(secret.uppercase()), "${file.name} holds a recovery key")
            }
        }
    }

    @Test
    fun `an issued key keeps the password, the policy and the duress password`() = runBlocking {
        val root = newRoot()
        val container = open(root)
        assertNotNull(container.setupVault(MASTER))
        container.vault.setAutoLockSeconds(300)
        container.vault.setDuressPassword("synthetic duress password")
        val key = assertNotNull(container.pendingRecoveryKey())

        assertTrue(container.vault.changeMasterPassword(MASTER, "$MASTER changed"))
        assertTrue(opens(root, key))
        assertNotNull(container.vault.beginRotation())
        assertTrue(opens(root, key))
        val fresh = vaultIn(root)
        assertEquals(UnlockOutcome.Duress, fresh.unlock("synthetic duress password"))
        assertEquals(UnlockOutcome.Success, fresh.unlock("$MASTER changed"))
        assertEquals(300, fresh.autoLockSeconds())
        fresh.lock()
        assertFailsWith<VaultLockedException> { fresh.issueRecoveryKey() }
        Unit
    }

    @Test
    fun `a vault that already existed is not asked again`() = runBlocking {
        val root = newRoot()
        val key = vaultIn(root).setup(MASTER).recoveryKey
        val container = open(root)
        assertEquals(UnlockOutcome.Success, container.vault.unlock(MASTER))
        assertNull(container.pendingRecoveryKey())
        assertTrue(opens(root, key))
    }

    @Test
    fun `opening with the recovery key proves that it is known`() = runBlocking {
        val root = newRoot()
        val container = open(root)
        val key = assertNotNull(container.setupVault(MASTER)).recoveryKey
        container.vault.lock()
        assertEquals(UnlockOutcome.Success, container.vault.unlockWithRecoveryKey(key))
        assertNull(container.pendingRecoveryKey())
        assertFalse(container.secrets.isRecoveryKeyPending())
        assertTrue(opens(root, key))
    }
}
