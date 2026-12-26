package net.wault.sync

import net.wault.item.ItemContent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.test.runTest
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
class PairingProtocolTest {

    private val time = AtomicLong(1_000L)
    private val opened = mutableListOf<SyncNode>()

    @AfterTest
    fun tearDown() {
        opened.forEach { it.close() }
        opened.clear()
    }

    private fun newNode(label: String, scope: CoroutineScope, withVault: Boolean = true): SyncNode {
        val node = SyncNode(label, scope, time)
        node.vault.setup("master password for $label")
        opened.add(node)
        return node
    }

    private fun protocolFor(node: SyncNode) =
        PairingProtocol(node.pairing, node.devices, node.vault, node.rotation)

    private fun offerFor(node: SyncNode, vaultId: String) =
        node.pairing.createOffer(vaultId, node.devices.localDevice(), null, "lan://127.0.0.1:1")

    @Test
    fun `two devices pair and end up holding the same data key`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this, withVault = false)

        host.items.load()
        host.items.create(ItemContent.Login(title = "GitHub", username = "eren", password = "hunter-two"))

        val vaultId = host.vault.vaultId()!!
        val hostOffer = offerFor(host, vaultId)
        val joinerOffer = offerFor(joiner, vaultId)

        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = listOf(
            async { protocolFor(host).host(hostPipe, hostOffer, enterJoinerCode = relay.hostEntersShownCode) },
            async {
                protocolFor(joiner).join(joinerPipe, hostOffer, joinerOffer, "master password for joiner", relay.joinerApproves)
            }
        ).awaitAll()

        assertTrue(outcomes.all { it is PairingOutcome.Paired }, "outcomes were $outcomes")

        assertContentEquals(
            host.vault.withDataKey { it.copyOf() },
            joiner.vault.withDataKey { it.copyOf() }
        )
    }

    @Test
    fun `both sides see the same short authentication string`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this, withVault = false)
        val vaultId = host.vault.vaultId()!!
        val hostOffer = offerFor(host, vaultId)
        val joinerOffer = offerFor(joiner, vaultId)

        var hostSas: String? = null
        var joinerSas: String? = null

        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        listOf(
            async { protocolFor(host).host(hostPipe, hostOffer, enterJoinerCode = relay.hostEntersShownCode) },
            async {
                protocolFor(joiner).join(joinerPipe, hostOffer, joinerOffer, "master password for joiner", relay.joinerApproves)
            }
        ).awaitAll()
        hostSas = relay.hostEntered
        joinerSas = relay.joinerShown

        assertNotNull(hostSas)
        assertEquals(hostSas, joinerSas)
        assertEquals(16, hostSas.length)
    }

    @Test
    fun `after pairing the two devices can sync`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this, withVault = false)

        host.items.load()
        host.items.create(ItemContent.Note(title = "Recovery codes", body = "abc-def"))

        val vaultId = host.vault.vaultId()!!
        val hostOffer = offerFor(host, vaultId)
        val joinerOffer = offerFor(joiner, vaultId)

        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        listOf(
            async { protocolFor(host).host(hostPipe, hostOffer, enterJoinerCode = relay.hostEntersShownCode) },
            async {
                protocolFor(joiner).join(joinerPipe, hostOffer, joinerOffer, "master password for joiner", relay.joinerApproves)
            }
        ).awaitAll()

        assertTrue(host.devices.peer(joiner.deviceId)?.pqRequired == true)
        assertTrue(joiner.devices.peer(host.deviceId)?.pqRequired == true)
        joiner.items.load()

        val (a, b) = connectedPipes()
        val synced = listOf(
            async { host.service.exchange(a, joiner.deviceId, initiator = true) },
            async { joiner.service.exchange(b, host.deviceId, initiator = false) }
        ).awaitAll()

        assertTrue(synced.all { it }, "sync exchange failed after pairing")
        assertEquals("Recovery codes", joiner.items.items.value.single().title)
    }

    @Test
    fun `declining on the host aborts and pairs nothing`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this, withVault = false)
        val vaultId = host.vault.vaultId()!!
        val hostOffer = offerFor(host, vaultId)
        val joinerOffer = offerFor(joiner, vaultId)

        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = listOf(
            async { protocolFor(host).host(hostPipe, hostOffer) { null } },
            async {
                protocolFor(joiner).join(joinerPipe, hostOffer, joinerOffer, "master password for joiner", relay.joinerApproves)
            }
        ).awaitAll()

        assertIs<PairingOutcome.Declined>(outcomes[0])
        assertIs<PairingOutcome.PeerDeclined>(outcomes[1])
        assertTrue(host.devices.peers().isEmpty())
        assertTrue(joiner.devices.peers().isEmpty())
    }

    @Test
    fun `declining on the joiner aborts and pairs nothing`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this, withVault = false)
        val vaultId = host.vault.vaultId()!!
        val hostOffer = offerFor(host, vaultId)
        val joinerOffer = offerFor(joiner, vaultId)

        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = listOf(
            async { protocolFor(host).host(hostPipe, hostOffer, enterJoinerCode = relay.hostEntersShownCode) },
            async {
                protocolFor(joiner).join(joinerPipe, hostOffer, joinerOffer, "master password for joiner", relay.joinerDecides(false))
            }
        ).awaitAll()

        assertIs<PairingOutcome.PeerDeclined>(outcomes[0])
        assertIs<PairingOutcome.Declined>(outcomes[1])
        assertTrue(host.devices.peers().isEmpty())
        assertTrue(joiner.devices.peers().isEmpty())
    }

    @Test
    fun `an impostor offering different keys produces a different short auth string`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this, withVault = false)
        val impostor = newNode("impostor", this, withVault = false)
        val vaultId = host.vault.vaultId()!!

        val hostOffer = offerFor(host, vaultId)
        val impostorOffer = offerFor(impostor, vaultId)
        val joinerOffer = offerFor(joiner, vaultId)

        var honestSas: String? = null
        var attackedSas: String? = null

        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        listOf(
            async { protocolFor(host).host(hostPipe, hostOffer, enterJoinerCode = relay.hostEntersShownCode) },
            async {
                protocolFor(joiner).join(joinerPipe, hostOffer, joinerOffer, "master password for joiner", relay.joinerApproves)
            }
        ).awaitAll()

        honestSas = relay.joinerShown
        val impostorRelay = PairingCodeRelay()
        val (impostorPipe, victimPipe) = connectedPipes()
        val victim = newNode("victim", this, withVault = false)
        val victimOffer = offerFor(victim, vaultId)
        listOf(
            async { protocolFor(impostor).host(impostorPipe, impostorOffer, enterJoinerCode = impostorRelay.hostEntersShownCode) },
            async {
                protocolFor(victim).join(victimPipe, impostorOffer, victimOffer, "master password for victim", impostorRelay.joinerApproves)
            }
        ).awaitAll()
        attackedSas = impostorRelay.joinerShown

        assertNotNull(honestSas)
        assertNotNull(attackedSas)
        assertTrue(honestSas != attackedSas, "a swapped peer must change the number the user compares")
    }

    @Test
    fun `pairing a device with itself is refused`() = runTest {
        val node = newNode("solo", this)
        val offer = offerFor(node, node.vault.vaultId()!!)

        val (a, b) = connectedPipes()
        val outcomes = listOf(
            async { protocolFor(node).host(a, offer) { error("a device paired with itself must not reach code entry") } },
            async { protocolFor(node).join(b, offer, offer, "master password for solo") { error("a device paired with itself must not show a code") } }
        ).awaitAll()

        assertTrue(outcomes.any { it is PairingOutcome.Failed })
        assertTrue(node.devices.peers().isEmpty())
    }

    @Test
    fun `the pairing code round-trips through a qr payload`() = runTest {
        val host = newNode("host", this)
        val offer = offerFor(host, host.vault.vaultId()!!)

        val payload = host.pairing.encodeOffer(offer)
        val matrix = net.wault.qr.encodeQr(payload)
        assertNotNull(matrix, "the pairing payload must fit in a QR code")
        assertTrue(matrix.size > 0)

        val decoded = host.pairing.decodeOffer(payload)
        assertNotNull(decoded)
        assertEquals(offer.deviceId, decoded.deviceId)
        assertContentEquals(offer.pairingNonce, decoded.pairingNonce)
    }

    @Test
    fun `hybrid peers never recreate a missing ratchet as a legacy session`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val vaultId = host.vault.vaultId()!!
        val hostOffer = offerFor(host, vaultId)
        val joinerOffer = offerFor(joiner, vaultId)
        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcomes = listOf(
            async { protocolFor(host).host(hostPipe, hostOffer, enterJoinerCode = relay.hostEntersShownCode) },
            async { protocolFor(joiner).join(joinerPipe, hostOffer, joinerOffer, "master password for joiner", relay.joinerApproves) }
        ).awaitAll()
        assertTrue(outcomes.all { it is PairingOutcome.Paired })
        val frame = assertNotNull(host.sessions.seal(joiner.deviceId, byteArrayOf(7)))
        val headerLength = (0..3).fold(0) { value, index -> (value shl 8) or (frame[index].toInt() and 255) }
        val header = net.wault.crypto.DoubleRatchet.Header.decode(frame.copyOfRange(4, 4 + headerLength))
        assertNotNull(assertNotNull(header).mlkemCt)
        joiner.db.waultDbQueries.deleteRatchetSession(host.deviceId)
        assertNull(joiner.sessions.open(host.deviceId, frame))
        assertNull(joiner.sessions.seal(host.deviceId, byteArrayOf(8)))
    }

    @Test
    fun `join refuses a vault with a deleted item and preserves its key`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val vaultId = host.vault.vaultId()!!
        joiner.items.load()
        val item = joiner.items.create(ItemContent.Note(title = "synthetic", body = "synthetic"))
        joiner.items.delete(item.id)
        assertTrue(joiner.items.items.value.isEmpty())
        val before = joiner.vault.withDataKey { it.copyOf() }
        val relay = PairingCodeRelay()
        val (hostPipe, joinerPipe) = connectedPipes()
        val outcome = protocolFor(joiner).join(
            joinerPipe, offerFor(host, vaultId), offerFor(joiner, vaultId), "master password for joiner"
        ) { error("ineligible vault must not reach approval") }
        assertIs<PairingOutcome.Failed>(outcome)
        assertContentEquals(before, joiner.vault.withDataKey { it.copyOf() })
        hostPipe.close()
        assertNull(hostPipe.receive())
    }

    @Test
    fun `known legacy peers re-pair to PQ without replacing either vault`() = runTest {
        val host = newNode("host", this)
        val joiner = newNode("joiner", this)
        val before = host.vault.withDataKey { it.copyOf() }
        joiner.vault.adoptDataKey(before, "master password for joiner")
        pair(host, joiner)
        val hostId = host.deviceId
        val joinerId = joiner.deviceId
        host.items.load()
        joiner.items.load()
        host.items.create(ItemContent.Note(title = "host synthetic", body = "test"))
        joiner.items.create(ItemContent.Note(title = "joiner synthetic", body = "test"))
        assertNotNull(host.sessions.seal(joinerId, byteArrayOf(1)))
        val vaultId = host.vault.vaultId()!!
        val hostOffer = offerFor(host, vaultId)
        val joinerOffer = offerFor(joiner, vaultId)
        val relay = PairingCodeRelay()
        val (a, b) = connectedPipes()
        val outcomes = listOf(
            async { protocolFor(host).host(a, hostOffer, enterJoinerCode = relay.hostEntersShownCode) },
            async { protocolFor(joiner).join(b, hostOffer, joinerOffer, null, relay.joinerApproves) }
        ).awaitAll()
        assertTrue(outcomes.all { it is PairingOutcome.Paired })
        assertTrue(host.devices.peer(joinerId)?.pqRequired == true)
        assertTrue(joiner.devices.peer(hostId)?.pqRequired == true)
        assertEquals(hostId, host.deviceId)
        assertEquals(joinerId, joiner.deviceId)
        assertContentEquals(before, joiner.vault.withDataKey { it.copyOf() })
        val message = byteArrayOf(7, 9)
        val frame = assertNotNull(host.sessions.seal(joinerId, message))
        assertContentEquals(message, joiner.sessions.open(hostId, frame))
        assertEquals("joiner synthetic", joiner.items.items.value.single().title)
    }

    @Test
    fun `staged vault recovery follows the durable database marker`() = runTest {
        val node = newNode("recovery", this)
        val password = "master password for recovery"
        val before = node.vault.withDataKey { it.copyOf() }
        val replacement = ByteArray(32) { 7 }

        assertFailsWith<IllegalStateException> {
            node.vault.adoptPairedDataKey(replacement, password, 1) { error("pre-commit interruption") }
        }
        assertIs<net.wault.security.UnlockOutcome.Error>(node.vault.unlock(password))
        node.vault.recoverPairedDataKey(null)
        assertIs<net.wault.security.UnlockOutcome.Success>(node.vault.unlock(password))
        assertContentEquals(before, node.vault.withDataKey { it.copyOf() })

        assertFailsWith<IllegalStateException> {
            node.vault.adoptPairedDataKey(replacement, password, 1) { marker ->
                node.db.waultDbQueries.transaction {
                    node.db.waultDbQueries.putKv(net.wault.device.PAIRING_COMMIT, marker)
                }
                error("post-commit interruption")
            }
        }
        val marker = assertNotNull(
            node.db.waultDbQueries.getKv(net.wault.device.PAIRING_COMMIT).executeAsOneOrNull()
        )
        assertFailsWith<IllegalStateException> { node.vault.recoverPairedDataKey(ByteArray(32)) }
        node.vault.recoverPairedDataKey(marker)
        node.vault.recoverPairedDataKey(marker)
        assertIs<net.wault.security.UnlockOutcome.Success>(node.vault.unlock(password))
        assertContentEquals(replacement, node.vault.withDataKey { it.copyOf() })
        assertEquals(1, node.vault.keyGeneration())
    }

    @Test
    fun `legacy offer cannot receive a data key or prompt approval`() = runTest {
        val host = newNode("host", this)
        val legacy = newNode("legacy", this)
        val vaultId = host.vault.vaultId()!!
        val (hostPipe, legacyPipe) = connectedPipes()
        val legacyOffer = PairingMessage.Offer(offerFor(legacy, vaultId))
        legacyPipe.send(kotlinx.serialization.json.Json.encodeToString(
            PairingMessage.serializer(), legacyOffer
        ).encodeToByteArray())
        val outcome = protocolFor(host).host(hostPipe, offerFor(host, vaultId)) {
            error("Legacy peer must not reach local approval")
        }
        assertIs<PairingOutcome.Failed>(outcome)
        assertTrue(outcome.reason.contains("Update"))
        hostPipe.close()
        assertNull(legacyPipe.receive())
        assertTrue(host.devices.peers().isEmpty())
    }

    @Test
    fun `garbage is not accepted as a pairing code`() = runTest {
        val host = newNode("host", this)
        assertNull(host.pairing.decodeOffer("https://example.com/not-a-pairing-code"))
    }

    private suspend fun CoroutineScope.pairAgain(host: SyncNode, joiner: SyncNode): List<PairingOutcome> {
        val vaultId = host.vault.vaultId()!!
        val hostOffer = offerFor(host, vaultId)
        val joinerOffer = offerFor(joiner, vaultId)
        val relay = PairingCodeRelay()
        val (a, b) = connectedPipes()
        val hosting = async { protocolFor(host).host(a, hostOffer, enterJoinerCode = relay.hostEntersShownCode) }
        val joining = async {
            protocolFor(joiner).join(b, hostOffer, joinerOffer, null, relay.joinerApproves).also { outcome ->
                if (outcome is PairingOutcome.Failed) b.close()
            }
        }
        return listOf(joining.await(), runCatching { hosting.await() }.getOrElse { PairingOutcome.Failed("closed") })
    }

    private suspend fun CoroutineScope.synchronise(left: SyncNode, right: SyncNode): Boolean {
        val (a, b) = connectedPipes()
        return listOf(
            async { left.service.exchange(a, right.deviceId, true) },
            async { right.service.exchange(b, left.deviceId, false) }
        ).awaitAll().all { it }
    }

    @Test
    fun `a removed device can be paired again and catches up`() = runTest {
        val owner = newNode("owner", this)
        val returning = newNode("returning", this)
        returning.vault.adoptDataKey(owner.vault.withDataKey { it.copyOf() }, "master password for returning")
        pair(owner, returning)
        listOf(owner, returning).forEach { it.items.load() }
        assertTrue(pairAgain(owner, returning).all { it is PairingOutcome.Paired })
        owner.items.create(ItemContent.Note(title = "before", body = ""))
        assertTrue(synchronise(owner, returning))

        owner.devices.revoke(returning.deviceId)
        assertTrue(owner.rotation.rotate()!!.succeeded)
        owner.items.load()
        owner.items.create(ItemContent.Note(title = "while away", body = ""))
        returning.items.create(ItemContent.Note(title = "made away", body = ""))
        assertNull(owner.devices.peer(returning.deviceId))

        val outcomes = pairAgain(owner, returning)
        assertTrue(outcomes.all { it is PairingOutcome.Paired }, "$outcomes")
        assertEquals(owner.vault.keyGeneration(), returning.vault.keyGeneration())
        assertContentEquals(owner.vault.withDataKey { it.copyOf() }, returning.vault.withDataKey { it.copyOf() })
        returning.items.load()
        assertTrue(synchronise(returning, owner))
        val expected = setOf("before", "while away", "made away")
        assertEquals(expected, owner.items.items.value.map { it.title }.toSet())
        assertEquals(expected, returning.items.items.value.map { it.title }.toSet())
    }

    @Test
    fun `a removed device cannot hand its old key back`() = runTest {
        val owner = newNode("owner", this)
        val removed = newNode("removed", this)
        removed.vault.adoptDataKey(owner.vault.withDataKey { it.copyOf() }, "master password for removed")
        pair(owner, removed)
        owner.devices.revoke(removed.deviceId)
        assertTrue(owner.rotation.rotate()!!.succeeded)
        val key = owner.vault.withDataKey { it.copyOf() }
        val vaultId = owner.vault.vaultId()!!
        val outcome = protocolFor(owner).join(
            connectedPipes().first, offerFor(removed, vaultId), offerFor(owner, vaultId), null
        ) { true }
        assertIs<PairingOutcome.Failed>(outcome)
        assertContentEquals(key, owner.vault.withDataKey { it.copyOf() })
        assertNull(owner.devices.peer(removed.deviceId))
    }

    @Test
    fun `an unknown device cannot use the identity of a removed one`() = runTest {
        val owner = newNode("owner", this)
        val removed = newNode("removed", this)
        val stranger = newNode("stranger", this)
        pair(owner, removed)
        owner.devices.revoke(removed.deviceId)
        val vaultId = owner.vault.vaultId()!!
        val forged = offerFor(stranger, vaultId).copy(deviceId = removed.deviceId)
        val (a, b) = connectedPipes()
        val hosting = async { protocolFor(owner).host(a, offerFor(owner, vaultId)) { null } }
        b.send(stranger.pairing.encodeMetadata(forged))
        assertIs<PairingOutcome.Failed>(hosting.await())
    }
}
