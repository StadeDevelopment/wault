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
import net.wault.security.FileVault
import net.wault.security.UnlockOutcome
import net.wault.security.Vault
import net.wault.security.VaultLockedException
import net.wault.security.WipeHooks
import net.wault.sync.PairingCodeRelay
import net.wault.sync.PairingOutcome
import net.wault.sync.connectedPipes
import net.wault.ui.i18n.AppLocale
import net.wault.ui.i18n.localeToStrings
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

class RecoveryKeyReminderTest {
    private val roots = mutableListOf<File>()
    private val opened = mutableListOf<AppContainer>()

    private class Joined(val root: File, val container: AppContainer, val oldKey: String)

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

    private fun newRoot(): File = Files.createTempDirectory("wault-reminder").toFile().also { roots.add(it) }

    private fun vaultIn(root: File) =
        FileVault(root, platformCrypto(), KdfParams(memoryKib = 1024, iterations = 1, parallelism = 1))

    private fun open(root: File, vault: Vault = vaultIn(root)) =
        AppContainer(database, vault, wipeHooks = WipeHooks({ true }, {})).also { opened.add(it) }

    private suspend fun reopen(joined: Joined, vault: Vault = vaultIn(joined.root)): AppContainer {
        joined.container.close()
        return open(joined.root, vault).also { assertEquals(UnlockOutcome.Success, it.vault.unlock(MASTER)) }
    }

    private fun opens(root: File, recoveryKey: String): Boolean =
        vaultIn(root).unlockWithRecoveryKey(recoveryKey) == UnlockOutcome.Success

    private suspend fun join(joiner: AppContainer) {
        val host = open(newRoot())
        assertNotNull(host.setupVault("$MASTER of the host"))
        val hostOffer = host.pairing.createOffer(host.vault.vaultId()!!, host.devices.localDevice(), null, "lan://127.0.0.1:1")
        val joinerOffer = joiner.pairing.createOffer(hostOffer.vaultId, joiner.devices.localDevice(), null, null)
        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = coroutineScope {
            listOf(
                async {
                    host.pairingProtocol.host(hostPipe, hostOffer, enterJoinerCode = relay.hostEntersShownCode)
                        .also { hostPipe.close() }
                },
                async {
                    joiner.pairingProtocol.join(joinerPipe, hostOffer, joinerOffer, MASTER, relay.joinerDecides(true))
                        .also { joinerPipe.close() }
                }
            ).awaitAll()
        }
        assertTrue(outcomes.all { it is PairingOutcome.Paired }, "outcomes were $outcomes")
    }

    private suspend fun joinedBeforeTheUpdate(): Joined {
        val root = newRoot()
        val oldKey = vaultIn(root).setup(MASTER).recoveryKey
        val container = open(root)
        assertEquals(UnlockOutcome.Success, container.vault.unlock(MASTER))
        join(container)
        return Joined(root, container, oldKey)
    }

    @Test
    fun `a paired vault from before the update is reminded until there is an answer`() = runBlocking {
        val joined = joinedBeforeTheUpdate()
        assertNull(joined.container.pendingRecoveryKey())
        assertTrue(joined.container.isRecoveryKeyReminderDue())
        val again = reopen(joined)
        assertNull(again.pendingRecoveryKey())
        assertTrue(again.isRecoveryKeyReminderDue())
        assertTrue(opens(joined.root, joined.oldKey))
        again.vault.lock()
        assertFalse(again.isRecoveryKeyReminderDue())
    }

    @Test
    fun `a vault without a paired device is not reminded`() = runBlocking {
        val root = newRoot()
        vaultIn(root).setup(MASTER)
        val container = open(root)
        assertEquals(UnlockOutcome.Success, container.vault.unlock(MASTER))
        assertFalse(container.isRecoveryKeyReminderDue())
        join(container)
        assertTrue(container.isRecoveryKeyReminderDue())
        container.devices.revoke(container.devices.peers().single().id)
        assertFalse(container.isRecoveryKeyReminderDue())
    }

    @Test
    fun `a vault made after the update is never reminded`() = runBlocking {
        val container = open(newRoot())
        assertNotNull(container.setupVault(MASTER))
        join(container)
        assertTrue(container.secrets.isRecoveryKeyPending())
        assertFalse(container.isRecoveryKeyReminderDue())
        assertNotNull(container.pendingRecoveryKey())
        container.recoveryKeyShown()
        assertFalse(container.isRecoveryKeyReminderDue())
    }

    @Test
    fun `saying that the key is known ends the reminder and keeps the key`() = runBlocking {
        val joined = joinedBeforeTheUpdate()
        assertTrue(joined.container.isRecoveryKeyReminderDue())
        joined.container.recoveryKeyIsKnown()
        assertFalse(joined.container.isRecoveryKeyReminderDue())
        val again = reopen(joined)
        assertNull(again.pendingRecoveryKey())
        assertFalse(again.isRecoveryKeyReminderDue())
        assertTrue(opens(joined.root, joined.oldKey))
    }

    @Test
    fun `opening with the recovery key answers the reminder`() = runBlocking {
        val joined = joinedBeforeTheUpdate()
        joined.container.vault.lock()
        assertEquals(UnlockOutcome.Success, joined.container.vault.unlockWithRecoveryKey(joined.oldKey))
        assertNull(joined.container.pendingRecoveryKey(openedWithRecoveryKey = true))
        assertFalse(joined.container.isRecoveryKeyReminderDue())
        assertFalse(reopen(joined).isRecoveryKeyReminderDue())
        assertTrue(opens(joined.root, joined.oldKey))
    }

    @Test
    fun `a new key replaces the old one and ends the reminder`() = runBlocking {
        val joined = joinedBeforeTheUpdate()
        assertTrue(opens(joined.root, joined.oldKey))
        val key = assertNotNull(joined.container.createRecoveryKey())
        assertNotEquals(joined.oldKey, key)
        assertTrue(opens(joined.root, key))
        assertFalse(opens(joined.root, joined.oldKey))
        joined.container.recoveryKeyShown()
        val again = reopen(joined)
        assertNull(again.pendingRecoveryKey())
        assertFalse(again.isRecoveryKeyReminderDue())
        assertTrue(opens(joined.root, key))
    }

    @Test
    fun `a key that was made but not shown is replaced at the next unlock`() = runBlocking {
        val joined = joinedBeforeTheUpdate()
        val unseen = assertNotNull(joined.container.createRecoveryKey())
        val again = reopen(joined)
        assertFalse(again.isRecoveryKeyReminderDue())
        val key = assertNotNull(again.pendingRecoveryKey())
        assertFalse(opens(joined.root, unseen))
        assertTrue(opens(joined.root, key))
    }

    @Test
    fun `the key is marked as pending before it is made`() = runBlocking {
        val joined = joinedBeforeTheUpdate()
        val inner = vaultIn(joined.root)
        val container = reopen(joined, object : Vault by inner {
            override fun issueRecoveryKey(): String? = error("synthetic interruption")
        })
        assertFailsWith<IllegalStateException> { container.createRecoveryKey() }
        assertTrue(container.secrets.isRecoveryKeyPending())
        assertTrue(opens(joined.root, joined.oldKey))
    }

    @Test
    fun `a locked vault makes no key and keeps the reminder`() = runBlocking {
        val joined = joinedBeforeTheUpdate()
        joined.container.vault.lock()
        assertFailsWith<VaultLockedException> { joined.container.createRecoveryKey() }
        assertTrue(reopen(joined).isRecoveryKeyReminderDue())
        assertTrue(opens(joined.root, joined.oldKey))
    }

    @Test
    fun `the reminder has its own text in every language`() {
        val texts = AppLocale.entries.map(::localeToStrings).map {
            listOf(it.recoveryKeyReminderTitle, it.recoveryKeyReminderBody, it.recoveryKeyReminderCreate, it.recoveryKeyReminderKnown)
        }
        assertTrue(texts.flatten().all { it.isNotBlank() && it.none(Char::isDigit) })
        assertEquals(texts.flatten().size, texts.flatten().toSet().size)
    }
}
