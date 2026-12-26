package net.wault.sync

import net.wault.crypto.zero
import net.wault.crypto.RatchetSerializer
import net.wault.crypto.RatchetSnapshot
import net.wault.device.DeviceManager
import net.wault.security.Vault
import net.wault.security.VaultRotation
import net.wault.transport.Connection
import net.wault.transport.handshakeLinkBinding
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

const val PAIRING_HELLO = "WAULT-PAIR/2"
internal const val LEGACY_PAIRING_HELLO = "WAULT-PAIR/1"
internal const val PAIRING_UPDATE_REQUIRED = "WAULT-PAIR-UPDATE-REQUIRED"
private const val STEP_TIMEOUT_MS = 30_000L
private const val CONFIRM_TIMEOUT_MS = 180_000L
const val PAIRING_CODE_ATTEMPTS = 3

data class PairingCodePrompt(val attemptsLeft: Int, val previousRejected: Boolean)

private sealed interface JoinerDecision {
    data class Proceed(val proof: ByteArray) : JoinerDecision
    data object Declined : JoinerDecision
    data object PeerDeclined : JoinerDecision
    data object TimedOut : JoinerDecision
}

@Serializable
sealed interface PairingMessage {

    @Serializable
    @SerialName("offer")
    data class Offer(val offer: PairingOffer) : PairingMessage

    @Serializable
    @SerialName("confirm")
    data class Confirm(val accepted: Boolean) : PairingMessage

    @Serializable
    @SerialName("key")
    data class KeyTransfer(
        val sealedDataKey: ByteArray,
        val generation: Int
    ) : PairingMessage {
        override fun equals(other: Any?): Boolean =
            other is KeyTransfer && generation == other.generation &&
                sealedDataKey.contentEquals(other.sealedDataKey)

        override fun hashCode(): Int = generation * 31 + sealedDataKey.contentHashCode()
    }

    @Serializable
    @SerialName("complete")
    data class Complete(val accepted: Boolean) : PairingMessage
}

sealed interface PairingOutcome {
    data class Paired(val peerDeviceId: String, val label: String) : PairingOutcome
    data object Declined : PairingOutcome
    data object PeerDeclined : PairingOutcome
    data object TimedOut : PairingOutcome
    data class Failed(val reason: String) : PairingOutcome
}

class PairingProtocol(
    private val pairing: PairingService,
    private val devices: DeviceManager,
    private val vault: Vault,
    private val rotation: VaultRotation,
    private val localItemCount: () -> Int = { 0 }
) {
    private val json = Json { encodeDefaults = true }
    private val persistence = Mutex()

    suspend fun host(
        connection: Connection,
        myOffer: PairingOffer,
        admit: suspend () -> Boolean = { true },
        enterJoinerCode: suspend (PairingCodePrompt) -> String?
    ): PairingOutcome {
        val metadata = receive(connection, STEP_TIMEOUT_MS) ?: return PairingOutcome.TimedOut
        val peer = pairing.decodeMetadata(metadata)
            ?: return PairingOutcome.Failed("Update both devices to Wault pairing v2")
        val returning = sameVault(myOffer, peer) && devices.matchesRevokedRecord(peer)
        if (!returning && !eligible(myOffer, peer)) return PairingOutcome.Failed("This device cannot be paired")
        if (!admit()) return PairingOutcome.Failed("This pairing offer is no longer available")
        val exchange = pairing.hybrid(devices.localDevice(), myOffer, peer, HybridRole.Host, connection.handshakeLinkBinding())
        try {
            val remote = HybridPairingWire.decodeOffer(receive(connection, STEP_TIMEOUT_MS) ?: return PairingOutcome.TimedOut)
                ?: return PairingOutcome.Failed("Invalid Wault v2 offer")
            connection.send(HybridPairingWire.encodeOffer(exchange.offer()))
            val localContribution = exchange.contribute(remote)
            connection.send(HybridPairingWire.encodeContribution(localContribution))
            val contribution = HybridPairingWire.decodeContribution(receive(connection, STEP_TIMEOUT_MS) ?: return PairingOutcome.TimedOut)
                ?: return PairingOutcome.Failed("Invalid Wault v2 contribution")
            val result = exchange.finish(contribution)
            try {
                val approved = verifyJoinerCode(result, enterJoinerCode)
                result.decideLocalApproval(approved)
                if (!approved) {
                    connection.send(declined)
                    return PairingOutcome.Declined
                }
                connection.send(result.confirmation())
                val proof = receive(connection, CONFIRM_TIMEOUT_MS) ?: return PairingOutcome.TimedOut
                if (proof.contentEquals(declined)) return PairingOutcome.PeerDeclined
                if (!result.confirmPeer(proof)) return PairingOutcome.Failed("Peer confirmation failed")
                val generation = vault.keyGeneration()
                val receipt = result.receipt(proof)
                val root = result.persistentRoot(proof)
                try {
                    val state = snapshot(result, proof)
                    try {
                        val sealed = vault.withDataKey { result.sealVaultKey(it, generation, proof) }
                        connection.send(transfer(generation, sealed))
                        val reply = receive(connection, STEP_TIMEOUT_MS) ?: return PairingOutcome.TimedOut
                        if (!pairing.verifyReceipt(receipt, reply)) return PairingOutcome.Failed("Pairing receipt failed")
                        persistence.withLock {
                            devices.rememberHybrid(peer, root, remote.ratchetKem, state, true, generation)
                        }
                        return PairingOutcome.Paired(peer.deviceId, peer.label)
                    } finally {
                        state.zero()
                    }
                } finally {
                    root.zero()
                    receipt.zero()
                }
            } finally {
                result.destroy()
            }
        } finally {
            exchange.abort()
        }
    }

    suspend fun join(
        connection: Connection,
        peerOffer: PairingOffer,
        myOffer: PairingOffer,
        masterPassword: String?,
        confirm: suspend (String) -> Boolean
    ): PairingOutcome {
        if (devices.matchesRevokedRecord(peerOffer)) {
            return PairingOutcome.Failed("You removed that device here. Show the code on this device and scan it with the other one")
        }
        if (!eligible(myOffer, peerOffer)) return PairingOutcome.Failed("This device cannot be paired")
        val rePairing = devices.matchesPairingRecord(peerOffer)
        if (!rePairing && (masterPassword == null || localItemCount() > 0 || !devices.canAdoptPairedVault())) {
            return PairingOutcome.Failed("This device cannot adopt a different vault")
        }

        val binding = connection.handshakeLinkBinding()
        connection.send(pairing.encodeMetadata(myOffer))
        val exchange = pairing.hybrid(devices.localDevice(), peerOffer, myOffer, HybridRole.Joiner, binding)
        try {
            connection.send(HybridPairingWire.encodeOffer(exchange.offer()))
            val frame = receive(connection, STEP_TIMEOUT_MS)
                ?: return PairingOutcome.Failed("No Wault v2 response. Check the connection and update both devices")
            if (frame.contentEquals(PAIRING_UPDATE_REQUIRED.encodeToByteArray())) {
                return PairingOutcome.Failed("Update both devices to Wault pairing v2")
            }
            val remote = HybridPairingWire.decodeOffer(frame)
                ?: return PairingOutcome.Failed("Invalid Wault v2 offer")
            val hostContribution = HybridPairingWire.decodeContribution(receive(connection, STEP_TIMEOUT_MS) ?: return PairingOutcome.TimedOut)
                ?: return PairingOutcome.Failed("Invalid Wault v2 contribution")
            val contribution = exchange.contribute(remote)
            connection.send(HybridPairingWire.encodeContribution(contribution))
            val result = exchange.finish(hostContribution)
            try {
                val proof = when (val decision = decideAsJoiner(connection, result, confirm)) {
                    is JoinerDecision.Proceed -> decision.proof
                    JoinerDecision.Declined -> {
                        connection.send(declined)
                        return PairingOutcome.Declined
                    }
                    JoinerDecision.PeerDeclined -> return PairingOutcome.PeerDeclined
                    JoinerDecision.TimedOut -> return PairingOutcome.TimedOut
                }
                if (!result.confirmPeer(proof)) return PairingOutcome.Failed("Peer confirmation failed")
                val receipt = result.receipt(proof)
                val root = result.persistentRoot(proof)
                try {
                    val state = snapshot(result, proof)
                    try {
                        connection.send(result.confirmation())
                        val transfer = receive(connection, STEP_TIMEOUT_MS) ?: return PairingOutcome.TimedOut
                        if (transfer.size != 64) return PairingOutcome.Failed("Invalid Wault v2 key transfer")
                        val generation = (0..3).fold(0) { value, index ->
                            (value shl 8) or (transfer[index].toInt() and 255)
                        }
                        val dataKey = result.openVaultKey(transfer.copyOfRange(4, 64), generation, proof)
                            ?: return PairingOutcome.Failed("Vault key authentication failed")
                        try {
                            persistence.withLock {
                                if (rePairing) {
                                    if (!devices.matchesPairingRecord(peerOffer) || !holdsDataKey(dataKey, generation)
                                    ) return PairingOutcome.Failed("Existing vault key differs. Keep both vaults and recover before re-pairing")
                                    devices.rememberHybrid(peerOffer, root, remote.ratchetKem, state, false, generation)
                                } else {
                                    if (localItemCount() > 0 || !devices.canAdoptPairedVault() ||
                                        devices.hasPairingRecord(peerOffer.deviceId)
                                    ) return PairingOutcome.Failed("Local vault changed while pairing")
                                    val identity = devices.exportLocalIdentity()
                                    vault.adoptPairedDataKey(dataKey, checkNotNull(masterPassword), generation) { marker ->
                                        devices.commitJoinedPeer(
                                            identity, peerOffer, root, remote.ratchetKem, state, dataKey, generation, marker
                                        )
                                    }
                                    devices.finishJoinedPeer()
                                }
                            }
                        } finally {
                            dataKey.zero()
                        }
                        connection.send(receipt.copyOf())
                        return PairingOutcome.Paired(peerOffer.deviceId, peerOffer.label)
                    } finally {
                        state.zero()
                    }
                } finally {
                    root.zero()
                    receipt.zero()
                }
            } finally {
                result.destroy()
            }
        } finally {
            exchange.abort()
        }
    }

    private suspend fun verifyJoinerCode(
        result: HybridPairingResult,
        enterJoinerCode: suspend (PairingCodePrompt) -> String?
    ): Boolean {
        var rejected = false
        for (attemptsLeft in PAIRING_CODE_ATTEMPTS downTo 1) {
            val entered = enterJoinerCode(PairingCodePrompt(attemptsLeft, rejected)) ?: return false
            if (result.matchesComparisonCode(entered)) return true
            rejected = true
        }
        return false
    }

    private suspend fun decideAsJoiner(
        connection: Connection,
        result: HybridPairingResult,
        confirm: suspend (String) -> Boolean
    ): JoinerDecision = coroutineScope {
        val hostProof = async { receive(connection, CONFIRM_TIMEOUT_MS) }
        val local = async { confirm(result.comparisonCode()) }
        val first = select<Any?> {
            hostProof.onAwait { proof -> HostProofArrived(proof) }
            local.onAwait { approved -> approved }
        }
        val proof: ByteArray?
        val approved: Boolean
        if (first is HostProofArrived) {
            proof = first.proof
            if (proof == null || proof.contentEquals(declined)) {
                local.cancel()
                return@coroutineScope if (proof == null) JoinerDecision.TimedOut else JoinerDecision.PeerDeclined
            }
            approved = local.await()
        } else {
            approved = first as Boolean
            if (!approved) {
                hostProof.cancel()
                result.decideLocalApproval(false)
                return@coroutineScope JoinerDecision.Declined
            }
            proof = hostProof.await()
        }
        result.decideLocalApproval(approved)
        when {
            !approved -> JoinerDecision.Declined
            proof == null -> JoinerDecision.TimedOut
            proof.contentEquals(declined) -> JoinerDecision.PeerDeclined
            else -> JoinerDecision.Proceed(proof)
        }
    }

    private class HostProofArrived(val proof: ByteArray?)

    private fun holdsDataKey(dataKey: ByteArray, generation: Int): Boolean {
        if (generation > vault.keyGeneration()) return rotation.adopt(dataKey, generation)?.succeeded == true
        return generation == vault.keyGeneration() && vault.withDataKey { pairing.verifyReceipt(it, dataKey) }
    }

    private fun sameVault(local: PairingOffer, peer: PairingOffer): Boolean =
        local.vaultId == peer.vaultId && local.deviceId != peer.deviceId

    private fun eligible(local: PairingOffer, peer: PairingOffer): Boolean =
        sameVault(local, peer) &&
            (!devices.hasPairingRecord(peer.deviceId) || devices.matchesPairingRecord(peer))

    private fun snapshot(result: HybridPairingResult, proof: ByteArray): ByteArray =
        json.encodeToString(
            RatchetSnapshot.serializer(),
            RatchetSerializer.toSnapshot(result.initializeRatchet(pairing.ratchet(), proof))
        ).encodeToByteArray()

    private fun transfer(generation: Int, sealed: ByteArray): ByteArray =
        ByteArray(4) { (generation ushr (24 - it * 8)).toByte() } + sealed

    private suspend fun receive(connection: Connection, timeout: Long): ByteArray? =
        withTimeoutOrNull(timeout) { connection.receive() }

    private companion object {
        val declined = byteArrayOf(0)
    }
}
