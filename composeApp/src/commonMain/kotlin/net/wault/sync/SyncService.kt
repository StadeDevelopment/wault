package net.wault.sync

import net.wault.transport.AnnouncingTransport
import net.wault.transport.LinkNegotiationFailed
import net.wault.crypto.zero
import net.wault.crypto.platformCrypto
import net.wault.device.DeviceManager
import net.wault.security.Vault
import net.wault.security.VaultRotation
import net.wault.transport.Connection
import net.wault.transport.handshakeLinkBinding
import net.wault.transport.ConnectionRegistry
import net.wault.transport.DiscoverableTransport
import net.wault.transport.TransportSettings
import net.wault.transport.TransportType
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import net.wault.currentTimeMillis

private const val LEGACY_SYNC_PREFIX = "WAULT/1 "
private const val HANDSHAKE_TIMEOUT_MS = 20_000L
private const val EXCHANGE_TIMEOUT_MS = 60_000L
private const val SYNC_INTERVAL_MS = 120_000L
const val REDISCOVERY_ANNOUNCEMENT_WINDOW_MS = 5L * 60L * 1000L

private class ExchangeTurn(val connection: Connection, val dialled: Boolean) {
    val ended = CompletableDeferred<Unit>()
}

class SyncService(
    private val transports: ConnectionRegistry,
    private val settings: TransportSettings,
    private val devices: DeviceManager,
    private val sessions: DeviceSessions,
    private val engine: SyncEngine,
    private val vault: Vault,
    private val rotation: VaultRotation,
    private val scope: CoroutineScope,
    private val isEnabled: () -> Boolean,
    private val clock: () -> Long = { currentTimeMillis() },
    private val work: CoroutineContext = Dispatchers.IO
) {
    private val statuses = MutableStateFlow<Map<String, PeerSyncStatus>>(emptyMap())
    val peerStatus: StateFlow<Map<String, PeerSyncStatus>> = statuses.asStateFlow()

    private fun record(peerId: String, outcome: SyncOutcome, detail: String = "") {
        statuses.value = statuses.value.toMutableMap().apply {
            val previous = this[peerId] ?: PeerSyncStatus()
            val now = clock()
            this[peerId] = previous.copy(
                outcome = outcome,
                lastAttemptMillis = if (outcome == SyncOutcome.Syncing) now else previous.lastAttemptMillis,
                lastSuccessMillis = if (outcome == SyncOutcome.Succeeded) now else previous.lastSuccessMillis,
                detail = detail
            )
        }
    }

    internal fun statusOf(peerId: String): PeerSyncStatus =
        statuses.value[peerId] ?: PeerSyncStatus()

    private val peerAuth = SyncPeerAuth(platformCrypto())
    private val turns = mutableMapOf<String, ExchangeTurn>()
    private val lifecycle = Mutex()
    @Volatile
    private var running = false

    @Volatile
    var pairingAcceptor: (suspend (Connection) -> Unit)? = null

    suspend fun start() = lifecycle.withLock {
        if (running || transports.all().isEmpty()) return@withLock
        val enabled = withContext(work) {
            transports.all().filter { settings.get(it.type).enabled }
        }
        running = true
        for (plugin in enabled) {
            scope.launch(work) {
                runCatching { plugin.start { connection -> serve(connection) } }
            }
        }
        scope.launch(work) { periodicSync() }
        Unit
    }

    suspend fun setTransportEnabled(type: TransportType, enabled: Boolean) = lifecycle.withLock {
        withContext(work) {
            settings.setEnabled(type, enabled)
            val plugin = transports.get(type) ?: return@withContext
            if (!enabled) runCatching { plugin.stop() }
            else if (running) scope.launch(work) { runCatching { plugin.start { connection -> serve(connection) } } }
        }
        Unit
    }

    fun isTransportEnabled(type: TransportType): Boolean = settings.get(type).enabled

    suspend fun stop(): Boolean = lifecycle.withLock {
        running = false
        withContext(work) {
            transports.all().map { transport ->
                try {
                    transport.stop()
                    true
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: Exception) {
                    false
                }
            }.all { it }
        }
    }

    suspend fun reconnectNearby() {
        val announce = withContext(work) { isEnabled() && settings.get(TransportType.LAN).enabled }
        if (announce) {
            transports.all().filterIsInstance<AnnouncingTransport>().forEach { transport ->
                runCatching { transport.openAnnouncementWindow(REDISCOVERY_ANNOUNCEMENT_WINDOW_MS) }
            }
        }
        syncNow()
    }

    suspend fun syncNow() = withContext(work) {
        if (!isEnabled()) return@withContext
        for (peer in devices.peers()) {
            scope.launch(work) { runCatching { dial(peer.id) } }
        }
    }

    private suspend fun periodicSync() {
        while (scope.isActive && running) {
            delay(SYNC_INTERVAL_MS)
            if (!isEnabled()) continue
            runCatching { syncNow() }
        }
    }

    private suspend fun dial(peerDeviceId: String) {
        val peer = devices.peer(peerDeviceId) ?: return
        val addresses = candidateAddresses(peer.onionAddress, peer.lanAddress)
        if (addresses.isEmpty()) {
            record(peerDeviceId, SyncOutcome.NoKnownAddress)
            return
        }

        record(peerDeviceId, SyncOutcome.Syncing)
        var reached = false
        var lastDetail = ""

        for (address in addresses) {
            val plugin = transports.all().firstOrNull { address.startsWith(it.type.scheme()) } ?: continue
            if (!settings.get(plugin.type).enabled) continue

            val attempt = runCatching { plugin.connect(address) }
            val connection = attempt.getOrNull()
            if (connection == null) {
                lastDetail = attempt.exceptionOrNull()?.describe() ?: address
                continue
            }
            reached = true

            val result = runCatching { exchange(connection, expectedPeerId = peerDeviceId, initiator = true) }
            runCatching { connection.close() }

            if (result.getOrDefault(false)) {
                record(peerDeviceId, SyncOutcome.Succeeded)
                return
            }
            lastDetail = result.exceptionOrNull()?.describe() ?: lastDetail
        }

        if (statusOf(peerDeviceId).outcome == SyncOutcome.Succeeded) return
        if (reached) {
            record(peerDeviceId, SyncOutcome.Rejected, lastDetail)
        } else {
            record(peerDeviceId, SyncOutcome.Unreachable, lastDetail)
        }
    }

    private suspend fun serve(connection: Connection) {
        val first = try {
            withTimeoutOrNull(HANDSHAKE_TIMEOUT_MS) { connection.receive() }
        } catch (_: LinkNegotiationFailed) {
            return
        }
        if (first == null) {
            runCatching { connection.close() }
            return
        }
        val text = first.decodeToString()

        if (text == LEGACY_PAIRING_HELLO) {
            runCatching { connection.send(PAIRING_UPDATE_REQUIRED.encodeToByteArray()) }
            runCatching { connection.close() }
            return
        }

        if (text == PAIRING_HELLO) {
            val acceptor = pairingAcceptor
            if (acceptor == null) {
                runCatching { connection.close() }
                return
            }
            runCatching { acceptor(connection) }
            runCatching { connection.close() }
            return
        }

        if (text.startsWith(LEGACY_SYNC_PREFIX)) {
            runCatching { connection.send(PAIRING_UPDATE_REQUIRED.encodeToByteArray()) }
        } else {
            runCatching { exchangeAuthenticated(connection, null, false, first) }
        }
        runCatching { connection.close() }
    }

    suspend fun dialForPairing(address: String): Connection? {
        val plugin = transports.all().firstOrNull { address.startsWith(it.type.scheme()) } ?: return null
        if (!settings.get(plugin.type).enabled) return null
        val connection = runCatching { plugin.connect(address) }.getOrElse {
            if (it is CancellationException) throw it
            null
        } ?: return null
        val sent = runCatching {
            connection.handshakeLinkBinding()
            connection.send(PAIRING_HELLO.encodeToByteArray())
        }
        if (sent.isFailure) {
            runCatching { connection.close() }
            val failure = sent.exceptionOrNull()
            if (failure is CancellationException) throw failure
            return null
        }
        return connection
    }

    private fun addressPayload(): ByteArray =
        transports.all().flatMap { plugin ->
            runCatching { plugin.selfAddresses() }.getOrDefault(emptyList())
        }.distinct().joinToString(",").encodeToByteArray()

    private fun rememberAddresses(peerId: String, advertised: List<String>) {
        if (advertised.isEmpty()) return

        val onion = advertised.firstOrNull { it.startsWith(TransportType.TOR.scheme()) }
        val lan = advertised.firstOrNull { it.startsWith(TransportType.LAN.scheme()) }
        if (onion == null && lan == null) return

        val existing = devices.peer(peerId) ?: return
        if (onion == existing.onionAddress && lan == existing.lanAddress) return

        runCatching {
            devices.updateAddresses(
                deviceId = peerId,
                onionAddress = onion ?: existing.onionAddress,
                lanAddress = lan ?: existing.lanAddress
            )
        }
    }

    internal suspend fun exchange(
        connection: Connection,
        expectedPeerId: String?,
        initiator: Boolean
    ): Boolean = exchangeAuthenticated(connection, expectedPeerId, initiator, null)

    private suspend fun exchangeAuthenticated(
        connection: Connection,
        expectedPeerId: String?,
        initiator: Boolean,
        firstFrame: ByteArray?
    ): Boolean {
        if (!isEnabled()) return false
        val channel = withTimeoutOrNull(HANDSHAKE_TIMEOUT_MS) {
            val local = devices.localDevice()
            if (initiator) {
                val peer = expectedPeerId?.let(devices::peer) ?: return@withTimeoutOrNull null
                peerAuth.initiate(connection, local, peer)
            } else {
                val first = firstFrame ?: connection.receive() ?: return@withTimeoutOrNull null
                val claimed = SyncPeerAuth.claimedPeer(first) ?: return@withTimeoutOrNull null
                if (expectedPeerId != null && expectedPeerId != claimed) return@withTimeoutOrNull null
                val peer = devices.peer(claimed) ?: return@withTimeoutOrNull null
                peerAuth.respond(connection, first, local, peer)
            }
        } ?: return false
        val peerId = channel.peerId
        try {
            val advertised = withTimeoutOrNull(HANDSHAKE_TIMEOUT_MS) {
                channel.exchangeAddresses(connection, addressPayload())
            } ?: return false
            val completed = withTimeoutOrNull(EXCHANGE_TIMEOUT_MS) {
                val opening = if (initiator) null else connection.receive() ?: return@withTimeoutOrNull false
                val turn = ExchangeTurn(connection, dialled = initiator)
                if (!takeTurn(peerId, turn)) return@withTimeoutOrNull false
                try {
                    if (opening == null) runInitiator(connection, peerId) else runResponder(connection, peerId, opening)
                } finally {
                    endTurn(peerId, turn)
                }
            } ?: false
            if (completed) {
                val addresses = advertised.decodeToString().split(',').map(String::trim).filter(String::isNotEmpty)
                rememberAddresses(peerId, addresses)
                record(peerId, SyncOutcome.Succeeded)
            }
            return completed
        } finally {
            channel.close()
        }
    }

    private suspend fun takeTurn(peerId: String, turn: ExchangeTurn): Boolean {
        while (true) {
            val holder = withPairingLock(turns) {
                turns[peerId].also { if (it == null) turns[peerId] = turn }
            } ?: return true
            if (turn.dialled) return false
            if (holder.dialled && devices.localDevice().id > peerId) runCatching { holder.connection.close() }
            holder.ended.await()
        }
    }

    private fun endTurn(peerId: String, turn: ExchangeTurn) {
        withPairingLock(turns) { turns.remove(peerId) }
        turn.ended.complete(Unit)
    }

    private suspend fun runInitiator(connection: Connection, peerId: String): Boolean {
        val myGeneration = vault.keyGeneration()
        val peerGeneration = devices.peer(peerId)?.keyGeneration ?: 0

        if (peerGeneration < myGeneration) {
            if (!sendRekey(connection, peerId, myGeneration)) return false
            val ack = receiveSealed(connection, peerId)
            if (ack !is SyncMessage.RekeyAck || ack.generation != myGeneration) return false
            devices.markKeyGeneration(peerId, myGeneration)
        }

        val push = engine.preparePush(peerId, myGeneration)
        if (!sendSealed(connection, peerId, push.message)) return false

        when (val response = receiveSealed(connection, peerId)) {
            is SyncMessage.Push -> {
                if (response.generation != myGeneration) {
                    devices.markKeyGeneration(peerId, response.generation)
                    return false
                }
                absorb(response, peerId)
                sendSealed(connection, peerId, SyncMessage.Ack(response.envelopeId, response.highWaterMark))
                engine.completePush(peerId, push, response.deltas)
                return true
            }

            is SyncMessage.RekeyRequest -> {
                devices.markKeyGeneration(peerId, response.currentGeneration)
                return false
            }

            else -> return false
        }
    }

    private suspend fun runResponder(connection: Connection, peerId: String, opening: ByteArray): Boolean {
        var myGeneration = vault.keyGeneration()

        var incoming = openSealed(peerId, opening) ?: return false

        if (incoming is SyncMessage.Rekey) {
            val rekey = incoming
            val accepted = try {
                if (devices.peer(peerId)?.pqRequired != true || rekey.generation < myGeneration) return false
                if (rekey.generation == myGeneration) {
                    val crypto = platformCrypto()
                    vault.withDataKey { crypto.constantTimeEquals(it, rekey.dataKey) } &&
                        (!vault.isRotationPending() || rotation.resumeIfPending()?.succeeded == true)
                } else {
                    rotation.adopt(rekey.dataKey, rekey.generation)?.succeeded == true
                }
            } finally {
                rekey.dataKey.zero()
            }
            if (!accepted) return false
            myGeneration = vault.keyGeneration()
            if (!sendSealed(connection, peerId, SyncMessage.RekeyAck(myGeneration))) return false
            incoming = receiveSealed(connection, peerId) ?: return false
        }

        val theirPush = incoming as? SyncMessage.Push ?: return false
        if (theirPush.generation != myGeneration) {
            sendSealed(connection, peerId, SyncMessage.RekeyRequest(myGeneration))
            return false
        }

        absorb(theirPush, peerId)

        val push = engine.preparePush(peerId, myGeneration)
        if (!sendSealed(connection, peerId, push.message)) return false

        val ack = receiveSealed(connection, peerId) as? SyncMessage.Ack ?: return false
        if (ack.envelopeId != push.message.envelopeId) return false
        engine.completePush(peerId, push, theirPush.deltas)
        devices.markKeyGeneration(peerId, myGeneration)
        return true
    }

    private fun absorb(push: SyncMessage.Push, peerId: String) {
        if (!engine.isDuplicate(push.envelopeId)) {
            engine.applyIncoming(push.deltas, peerId)
            engine.markProcessed(push.envelopeId, peerId)
        }
        engine.recordPulled(peerId, push.highWaterMark)
    }

    private suspend fun sendRekey(connection: Connection, peerId: String, generation: Int): Boolean {
        if (devices.peer(peerId)?.pqRequired != true) return false
        val message = vault.withDataKey { dataKey ->
            SyncMessage.Rekey(
                envelopeId = engine.newEnvelopeId(),
                generation = generation,
                dataKey = dataKey.copyOf()
            )
        }
        return try {
            sendSealed(connection, peerId, message)
        } finally {
            message.dataKey.zero()
        }
    }

    private suspend fun sendSealed(connection: Connection, peerId: String, message: SyncMessage): Boolean {
        val sealed = sessions.seal(peerId, engine.encode(message)) ?: return false
        return runCatching { connection.send(sealed) }.isSuccess
    }

    private suspend fun receiveSealed(connection: Connection, peerId: String): SyncMessage? {
        val frame = connection.receive() ?: return null
        return openSealed(peerId, frame)
    }

    private suspend fun openSealed(peerId: String, frame: ByteArray): SyncMessage? {
        val plaintext = sessions.open(peerId, frame) ?: return null
        return runCatching { engine.decode(plaintext) }.getOrNull()
    }

    private fun candidateAddresses(onion: String?, lan: String?): List<String> {
        val discovered = transports.all()
            .filterIsInstance<DiscoverableTransport>()
            .flatMap { it.discoveredPeers() }
        return (listOfNotNull(lan) + discovered + listOfNotNull(onion)).distinct()
    }
}

private fun TransportType.scheme(): String = when (this) {
    TransportType.TOR -> "tor://"
    TransportType.LAN -> "lan://"
}

private fun Throwable.describe(): String =
    message?.takeIf { it.isNotBlank() } ?: this::class.simpleName.orEmpty()
