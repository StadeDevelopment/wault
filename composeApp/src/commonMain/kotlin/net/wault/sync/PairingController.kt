package net.wault.sync

import kotlinx.coroutines.CancellationException

import net.wault.device.DeviceManager
import net.wault.security.Vault
import net.wault.transport.AnnouncingTransport
import net.wault.transport.ConnectionRegistry
import net.wault.transport.TransportType
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

internal expect fun <T> withPairingLock(lock: Any, block: () -> T): T

const val PAIRING_ANNOUNCEMENT_WINDOW_MS = 10L * 60L * 1000L

sealed interface PairingState {
    data object Idle : PairingState
    data class Showing(val payload: String) : PairingState
    data object Connecting : PairingState
    data class Confirming(val shortAuthString: String) : PairingState
    data class EnteringCode(val attemptsLeft: Int, val previousRejected: Boolean) : PairingState
    data object Working : PairingState
    data class Done(val label: String) : PairingState
    data class Error(val reason: String) : PairingState
}

class PairingController(
    private val protocol: PairingProtocol,
    private val pairing: PairingService,
    private val devices: DeviceManager,
    private val vault: Vault,
    private val transports: ConnectionRegistry,
    private val sync: SyncService,
    private val networkDispatcher: CoroutineDispatcher = Dispatchers.IO
) {
    private val _state = MutableStateFlow<PairingState>(PairingState.Idle)
    val state: StateFlow<PairingState> = _state.asStateFlow()

    private var confirmation: CompletableDeferred<Boolean>? = null
    private var codeEntry: CompletableDeferred<String?>? = null
    private val lock = Any()
    private var active: Any? = null

    private fun announceOnLan(open: Boolean) {
        transports.all().filterIsInstance<AnnouncingTransport>().forEach { transport ->
            runCatching {
                if (open) transport.openAnnouncementWindow(PAIRING_ANNOUNCEMENT_WINDOW_MS)
                else transport.closeAnnouncementWindow()
            }
        }
    }

    private fun begin(): Any = withPairingLock(lock) {
        clear()
        announceOnLan(true)
        Any().also {
            active = it
            _state.value = PairingState.Connecting
        }
    }

    private fun clear() {
        if (active != null) announceOnLan(false)
        active = null
        sync.pairingAcceptor = null
        val pending = confirmation
        confirmation = null
        pending?.complete(false)
        val entry = codeEntry
        codeEntry = null
        entry?.complete(null)
    }

    private fun finish(attempt: Any, state: PairingState) = withPairingLock(lock) {
        if (active === attempt) {
            clear()
            _state.value = state
        }
    }

    fun currentPayload(): String? = (_state.value as? PairingState.Showing)?.payload

    suspend fun startHosting() {
        val attempt = begin()
        runOnNetworkDispatcher(networkDispatcher) { prepareOffer(attempt) }
    }

    private suspend fun prepareOffer(attempt: Any) {
        val vaultId = vault.vaultId()
        if (vaultId == null) {
            finish(attempt, PairingState.Error("this device has no vault yet"))
            return
        }

        awaitReachableAddress(setOf(TransportType.LAN, TransportType.TOR), LAN_READINESS_TIMEOUT_MS)

        val onion = transports.get(TransportType.TOR)?.selfAddress()
        val lan = transports.get(TransportType.LAN)?.selfAddress()
        if (onion == null && lan == null) {
            finish(attempt, PairingState.Error("this device is not reachable yet, check Sync settings"))
            return
        }

        val offer = pairing.createOffer(
            vaultId = vaultId,
            device = devices.localDevice(),
            onionAddress = onion,
            lanHint = lan
        )
        val payload = pairing.encodeOffer(offer)
        withPairingLock(lock) {
            if (active !== attempt) return@withPairingLock
            sync.pairingAcceptor = accept@{ connection ->
                if (withPairingLock(lock) { active !== attempt || sync.pairingAcceptor == null }) return@accept
                var claimed = false
                val claim: suspend () -> Boolean = {
                    withPairingLock(lock) {
                        if (active === attempt && sync.pairingAcceptor != null) {
                            sync.pairingAcceptor = null
                            _state.value = PairingState.Connecting
                            claimed = true
                        }
                        claimed
                    }
                }
                val outcome = try {
                    protocol.host(connection, offer, claim) { prompt -> awaitCodeEntry(attempt, prompt) }
                } catch (cancelled: CancellationException) {
                    if (claimed) finish(attempt, PairingState.Idle)
                    throw cancelled
                } catch (_: Exception) {
                    PairingOutcome.Failed("Wault v2 pairing failed")
                }
                if (claimed) applyOutcome(attempt, outcome)
            }
            _state.value = PairingState.Showing(payload)
        }
    }

    suspend fun join(scanned: String, masterPassword: String?) {
        val attempt = begin()
        runOnNetworkDispatcher(networkDispatcher) { joinOnNetworkDispatcher(attempt, scanned, masterPassword) }
    }

    private suspend fun joinOnNetworkDispatcher(attempt: Any, scanned: String, masterPassword: String?) {
        val peerOffer = pairing.decodeOffer(scanned)
        if (peerOffer == null) {
            finish(attempt, PairingState.Error(
                if (scanned.trim().startsWith("wault://pair?d=")) "Update both devices to Wault pairing v2"
                else "that is not a Wault pairing code"
            ))
            return
        }

        val advertised = advertisedTransportTypes(peerOffer.lanHint, peerOffer.onionAddress)
        awaitReachableAddress(advertised, readinessTimeoutFor(advertised))

        val myOffer = pairing.createOffer(
            vaultId = peerOffer.vaultId,
            device = devices.localDevice(),
            onionAddress = transports.get(TransportType.TOR)?.selfAddress(),
            lanHint = transports.get(TransportType.LAN)?.selfAddress()
        )

        val addresses = listOfNotNull(peerOffer.lanHint, peerOffer.onionAddress)
        if (addresses.isEmpty()) {
            finish(attempt, PairingState.Error("that device did not advertise a reachable address"))
            return
        }

        for (address in addresses) {
            val connection = sync.dialForPairing(address) ?: continue
            val outcome = runCatching {
                protocol.join(connection, peerOffer, myOffer, masterPassword) { sas ->
                    awaitConfirmation(attempt, sas)
                }
            }.also {
                runCatching { connection.close() }
            }.getOrElse {
                if (it is CancellationException) throw it
                PairingOutcome.Failed("Wault v2 pairing failed")
            }
            applyOutcome(attempt, outcome)
            return
        }
        finish(attempt, PairingState.Error("could not reach that device"))
    }

    fun confirm(accepted: Boolean) {
        withPairingLock(lock) { confirmation }?.complete(accepted)
    }

    fun submitCode(code: String?) {
        withPairingLock(lock) { codeEntry }?.complete(code)
    }

    fun cancel() = withPairingLock(lock) {
        clear()
        _state.value = PairingState.Idle
    }

    private suspend fun awaitReachableAddress(required: Set<TransportType>, timeoutMillis: Long): TransportType? {
        runCatching { sync.start() }
        return awaitTransportReadiness(required, timeoutMillis) { type -> transports.get(type)?.selfAddress() != null }
    }

    private suspend fun awaitConfirmation(attempt: Any, sas: String): Boolean {
        val deferred = CompletableDeferred<Boolean>()
        withPairingLock(lock) {
            if (active !== attempt) deferred.complete(false)
            else {
                confirmation = deferred
                _state.value = PairingState.Confirming(sas)
            }
        }
        val accepted = deferred.await()
        return withPairingLock(lock) {
            if (active !== attempt || confirmation !== deferred) false
            else {
                confirmation = null
                if (accepted) _state.value = PairingState.Working
                accepted
            }
        }
    }

    private suspend fun awaitCodeEntry(attempt: Any, prompt: PairingCodePrompt): String? {
        val deferred = CompletableDeferred<String?>()
        withPairingLock(lock) {
            if (active !== attempt) deferred.complete(null)
            else {
                codeEntry = deferred
                _state.value = PairingState.EnteringCode(prompt.attemptsLeft, prompt.previousRejected)
            }
        }
        val entered = deferred.await()
        return withPairingLock(lock) {
            if (active !== attempt || codeEntry !== deferred) null
            else {
                codeEntry = null
                if (entered != null) _state.value = PairingState.Working
                entered
            }
        }
    }

    private suspend fun applyOutcome(attempt: Any, outcome: PairingOutcome) {
        val result = when (outcome) {
            is PairingOutcome.Paired -> {
                devices.load()
                runCatching { sync.syncNow() }
                PairingState.Done(outcome.label)
            }

            PairingOutcome.Declined -> PairingState.Error("you declined the pairing")
            PairingOutcome.PeerDeclined -> PairingState.Error("the other device declined")
            PairingOutcome.TimedOut -> PairingState.Error("the other device stopped responding")
            is PairingOutcome.Failed -> PairingState.Error(outcome.reason)
        }
        finish(attempt, result)
    }
}
