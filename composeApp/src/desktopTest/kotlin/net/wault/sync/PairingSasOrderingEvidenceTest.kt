package net.wault.sync

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withTimeoutOrNull
import net.wault.item.ItemContent
import net.wault.transport.Connection
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
class PairingSasOrderingEvidenceTest {

    private val time = AtomicLong(1_000L)
    private val opened = mutableListOf<SyncNode>()

    @AfterTest
    fun tearDown() {
        opened.forEach { it.close() }
        opened.clear()
    }

    private fun newNode(label: String, scope: CoroutineScope): SyncNode {
        val node = SyncNode(label, scope, time)
        node.vault.setup("master password for $label")
        opened.add(node)
        return node
    }

    private fun protocolFor(node: SyncNode) = PairingProtocol(node.pairing, node.devices, node.vault, node.rotation)

    private fun offerFor(node: SyncNode, vaultId: String) =
        node.pairing.createOffer(vaultId, node.devices.localDevice(), null, "lan://127.0.0.1:1")

    private fun sameKey(host: SyncNode, joiner: SyncNode): Boolean =
        runCatching { host.vault.withDataKey { hostKey -> joiner.vault.withDataKey { it.contentEquals(hostKey) } } }
            .getOrDefault(false)

    private fun assertNothingPaired(host: SyncNode, joiner: SyncNode, outcomes: List<Any?>) {
        assertFalse(outcomes.any { it is PairingOutcome.Paired }, "outcomes were $outcomes")
        assertTrue(host.devices.peers().isEmpty(), "host kept a device record")
        assertTrue(joiner.devices.peers().isEmpty(), "joiner kept a device record")
        assertFalse(sameKey(host, joiner), "the joiner received the vault key")
    }

    private class HostFrames(private val inner: Connection, private val rewrite: suspend (Int, ByteArray) -> ByteArray?) : Connection {
        private var index = 0
        val sent = mutableListOf<ByteArray>()
        override val remoteAddress: String get() = inner.remoteAddress
        override suspend fun send(frame: ByteArray) {
            val replaced = rewrite(index++, frame)
            if (replaced == null) {
                inner.close()
                return
            }
            sent.add(replaced.copyOf())
            inner.send(replaced)
        }
        override suspend fun receive(): ByteArray? = inner.receive()
        override suspend fun close() = inner.close()
    }

    private suspend fun CoroutineScope.pairWith(
        host: SyncNode,
        joiner: SyncNode,
        hostPipe: Connection,
        joinerPipe: Connection,
        enter: suspend (PairingCodePrompt) -> String?,
        joinerConfirm: suspend (String) -> Boolean
    ): List<Any?> {
        val vaultId = host.vault.vaultId()!!
        val hostOffer = offerFor(host, vaultId)
        val joinerOffer = offerFor(joiner, vaultId)
        return listOf(
            async { runCatching { protocolFor(host).host(hostPipe, hostOffer, enterJoinerCode = enter) }.getOrElse { it } },
            async { runCatching { protocolFor(joiner).join(joinerPipe, hostOffer, joinerOffer, "master password for ${joiner.label}", joinerConfirm) }.getOrElse { it } }
        ).awaitAll()
    }

    @Test
    fun `the joiner shows its code before the host has to decide`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val joinerCode = CompletableDeferred<String>()
        var joinerCodeVisibleWhenHostDecided = false
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = pairWith(host, joiner, hostPipe, joinerPipe, enter = {
            val seen = withTimeoutOrNull(60_000) { joinerCode.await() }
            joinerCodeVisibleWhenHostDecided = seen != null
            seen
        }, joinerConfirm = { code ->
            joinerCode.complete(code)
            true
        })

        assertTrue(joinerCodeVisibleWhenHostDecided, "the host is asked to compare a code the joiner has not shown yet")
        assertTrue(outcomes.all { it is PairingOutcome.Paired }, "outcomes were $outcomes")
    }

    @Test
    fun `a holder of the pairing code cannot take the vault key without the host seeing a second code`() = runTest {
        val host = newNode("host", this)
        val intruder = newNode("intruder", this)
        host.items.load()
        host.items.create(ItemContent.Login(title = "Synthetic", username = "synthetic", password = "synthetic-secret"))
        val prompts = mutableListOf<PairingCodePrompt>()
        val (hostPipe, intruderPipe) = connectedPipes()
        val outcomes = pairWith(host, intruder, hostPipe, intruderPipe, enter = { prompt ->
            prompts.add(prompt)
            "0000000000000000"
        }, joinerConfirm = { true })

        assertNothingPaired(host, intruder, outcomes)
        assertIs<PairingOutcome.Declined>(outcomes[0])
        assertEquals(listOf(3, 2, 1), prompts.map { it.attemptsLeft })
    }

    @Test
    fun `a mistyped code can be corrected and the devices pair`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val relay = PairingCodeRelay()
        val prompts = mutableListOf<PairingCodePrompt>()
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = pairWith(host, joiner, hostPipe, joinerPipe, enter = { prompt ->
            prompts.add(prompt)
            val code = relay.hostEntersShownCode(prompt)!!
            if (prompt.attemptsLeft == 3) code.reversed() else code.uppercase().chunked(4).joinToString(" ")
        }, joinerConfirm = relay.joinerApproves)

        assertTrue(outcomes.all { it is PairingOutcome.Paired }, "outcomes were $outcomes")
        assertEquals(listOf(PairingCodePrompt(3, false), PairingCodePrompt(2, true)), prompts)
        assertTrue(sameKey(host, joiner))
    }

    @Test
    fun `three wrong codes decline and transfer nothing`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = pairWith(host, joiner, hostPipe, joinerPipe, enter = { "ffffffffffffffff" }, joinerConfirm = { true })

        assertNothingPaired(host, joiner, outcomes)
        assertIs<PairingOutcome.Declined>(outcomes[0])
        assertIs<PairingOutcome.PeerDeclined>(outcomes[1])
    }

    @Test
    fun `the joiner times out when the host never enters the code`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = pairWith(host, joiner, hostPipe, joinerPipe, enter = {
            delay(200_000)
            null
        }, joinerConfirm = { true })

        assertNothingPaired(host, joiner, outcomes)
        assertIs<PairingOutcome.TimedOut>(outcomes[1])
    }

    @Test
    fun `the host times out when the joiner never approves`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = pairWith(host, joiner, hostPipe, joinerPipe, enter = relay.hostEntersShownCode, joinerConfirm = { code ->
            relay.joinerDecides(true)(code)
            delay(400_000)
            true
        })

        assertNothingPaired(host, joiner, outcomes)
        assertIs<PairingOutcome.TimedOut>(outcomes[0])
    }

    @Test
    fun `a forged host confirmation is rejected and no key is accepted`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val relay = PairingCodeRelay()
        val (rawHost, joinerPipe) = connectedPipes()
        val hostPipe = HostFrames(rawHost) { index, frame ->
            if (index == 2) frame.copyOf().also { it[0] = (it[0].toInt() xor 1).toByte() } else frame
        }
        val outcomes = pairWith(host, joiner, hostPipe, joinerPipe, relay.hostEntersShownCode, relay.joinerApproves)

        assertNothingPaired(host, joiner, outcomes)
        assertEquals(PairingOutcome.Failed("Peer confirmation failed"), outcomes[1])
    }

    @Test
    fun `a confirmation from an earlier session is rejected`() = runTest {
        val host = newNode("host", this)
        val first = newNode("first", this)
        val second = newNode("second", this)
        val firstRelay = PairingCodeRelay()
        val (rawFirst, firstPipe) = connectedPipes()
        val recorded = HostFrames(rawFirst) { _, frame -> frame }
        val firstOutcomes = pairWith(host, first, recorded, firstPipe, firstRelay.hostEntersShownCode, firstRelay.joinerDecides(false))
        assertIs<PairingOutcome.PeerDeclined>(firstOutcomes[0])
        val staleConfirmation = recorded.sent[2]

        val relay = PairingCodeRelay()
        val (rawSecond, secondPipe) = connectedPipes()
        val replaying = HostFrames(rawSecond) { index, frame -> if (index == 2) staleConfirmation.copyOf() else frame }
        val outcomes = pairWith(host, second, replaying, secondPipe, relay.hostEntersShownCode, relay.joinerApproves)

        assertNothingPaired(host, second, outcomes)
        assertEquals(PairingOutcome.Failed("Peer confirmation failed"), outcomes[1])
    }

    @Test
    fun `a connection lost after the contributions leaves nothing behind`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val relay = PairingCodeRelay()
        val (rawHost, joinerPipe) = connectedPipes()
        val hostPipe = HostFrames(rawHost) { index, frame -> if (index == 2) null else frame }
        val outcomes = pairWith(host, joiner, hostPipe, joinerPipe, relay.hostEntersShownCode, relay.joinerApproves)

        assertNothingPaired(host, joiner, outcomes)
    }

    @Test
    fun `locking the host vault during code entry transfers nothing`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = pairWith(host, joiner, hostPipe, joinerPipe, enter = { prompt ->
            val code = relay.hostEntersShownCode(prompt)
            host.vault.lock()
            code
        }, joinerConfirm = relay.joinerApproves)

        assertFalse(outcomes.any { it is PairingOutcome.Paired }, "outcomes were $outcomes")
        assertTrue(host.devices.peers().isEmpty())
        assertTrue(joiner.devices.peers().isEmpty())
        host.vault.unlock("master password for host")
        assertFalse(sameKey(host, joiner))
    }

    @Test
    fun `wiping the host vault during code entry transfers nothing`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val relay = PairingCodeRelay()
        val joinerKey = joiner.vault.withDataKey { it.copyOf() }
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = pairWith(host, joiner, hostPipe, joinerPipe, enter = { prompt ->
            val code = relay.hostEntersShownCode(prompt)
            host.vault.wipe()
            code
        }, joinerConfirm = relay.joinerApproves)

        assertFalse(outcomes.any { it is PairingOutcome.Paired }, "outcomes were $outcomes")
        assertTrue(joiner.devices.peers().isEmpty())
        assertTrue(joiner.vault.withDataKey { it.contentEquals(joinerKey) })
    }
}
