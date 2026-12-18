package net.wault.sync

import net.wault.crypto.CryptoApi
import net.wault.crypto.DoubleRatchet
import net.wault.crypto.KeyPair
import net.wault.crypto.PqCrypto
import net.wault.crypto.zero
import net.wault.device.LocalDevice

internal const val HYBRID_PAIRING_VERSION = 2

internal enum class HybridRole {
    Host,
    Joiner
}

internal data class HybridOffer(
    val version: Int,
    val role: HybridRole,
    val nonce: ByteArray,
    val ephemeralDh: ByteArray,
    val ephemeralKem: ByteArray,
    val ratchetKem: ByteArray
)

internal data class HybridContribution(val ciphertext: ByteArray, val signature: ByteArray)

private fun frame(domain: String, vararg fields: ByteArray): ByteArray {
    val label = domain.encodeToByteArray()
    val segments = listOf(label) + fields.toList()
    val buffer = ByteArray(segments.sumOf { 4 + it.size })
    var offset = 0
    for (part in segments) {
        for (shift in 24 downTo 0 step 8) buffer[offset++] = (part.size ushr shift).toByte()
        part.copyInto(buffer, offset)
        offset += part.size
    }
    return buffer
}

private fun HybridOffer.encoded() = frame(
    "wault-pair-v2-offer",
    byteArrayOf(version.toByte(), if (role == HybridRole.Host) 0 else 1),
    nonce, ephemeralDh, ephemeralKem, ratchetKem
)

internal class HybridPairingV2(
    private val crypto: CryptoApi,
    private val pq: PqCrypto,
    private val local: LocalDevice,
    trustedPeerSigningKey: ByteArray,
    trustedPeerAgreementKey: ByteArray,
    role: HybridRole,
    private val pairingContext: ByteArray = byteArrayOf()
) {
    private val trustedPeerSigningKey = trustedPeerSigningKey.copyOf()
    private val trustedPeerAgreementKey = trustedPeerAgreementKey.copyOf()
    private val ephemeralDh = crypto.generateAgreementKeyPair()
    private val ephemeralKem = pq.generateMlKemKeyPair()
    private val ratchetKem = pq.generateMlKemKeyPair()
    private var pending: Pending? = null
    private var started = false
    private var closed = false

    private val own = HybridOffer(
        HYBRID_PAIRING_VERSION, role, crypto.randomBytes(32),
        ephemeralDh.publicKey, ephemeralKem.publicKey, ratchetKem.publicKey
    )

    fun offer(): HybridOffer {
        check(!closed)
        return own.copy(
            nonce = own.nonce.copyOf(),
            ephemeralDh = own.ephemeralDh.copyOf(),
            ephemeralKem = own.ephemeralKem.copyOf(),
            ratchetKem = own.ratchetKem.copyOf()
        )
    }

    private data class Pending(
        val transcript: ByteArray,
        val peerRatchetKem: ByteArray,
        val dh: ByteArray,
        val outboundSharedSecret: ByteArray,
        val outboundCiphertext: ByteArray
    )

    fun contribute(peer: HybridOffer): HybridContribution {
        check(!started && !closed)
        started = true
        return try {
            makeContribution(peer)
        } catch (failure: Throwable) {
            abort()
            throw failure
        }
    }

    private fun makeContribution(peer: HybridOffer): HybridContribution {
        require(peer.version == HYBRID_PAIRING_VERSION && peer.role != own.role)
        require(peer.nonce.size == 32 && peer.ephemeralDh.size == 32)
        require(peer.ephemeralKem.size == 1184 && peer.ratchetKem.size == 1184)
        require(local.agreement.publicKey.size == 32 && trustedPeerAgreementKey.size == 32)
        require(trustedPeerSigningKey.size == 32 && !local.signing.publicKey.contentEquals(trustedPeerSigningKey))
        val ownRoleIsHost = own.role == HybridRole.Host
        val transcript = if (ownRoleIsHost) {
            frame("wault-pair-v2-transcript", local.signing.publicKey, local.agreement.publicKey, trustedPeerSigningKey, trustedPeerAgreementKey, own.encoded(), peer.encoded(), pairingContext)
        } else {
            frame("wault-pair-v2-transcript", trustedPeerSigningKey, trustedPeerAgreementKey, local.signing.publicKey, local.agreement.publicKey, peer.encoded(), own.encoded(), pairingContext)
        }
        val dh = crypto.keyAgreement(ephemeralDh.privateKey, peer.ephemeralDh)
        try {
            require(dh.size == 32 && dh.any { it != 0.toByte() })
            val kem = pq.mlkemEncapsulate(peer.ephemeralKem)
            try {
                check(kem.ciphertext.size == 1088 && kem.sharedSecret.size == 32)
                val signature = crypto.sign(local.signing.privateKey, contributionMessage(own.role, transcript, kem.ciphertext))
                pending = Pending(transcript, peer.ratchetKem.copyOf(), dh, kem.sharedSecret, kem.ciphertext.copyOf())
                return HybridContribution(kem.ciphertext, signature)
            } finally {
                if (pending == null) kem.sharedSecret.zero()
            }
        } finally {
            ephemeralDh.privateKey.zero()
            if (pending == null) {
                dh.zero()
                ephemeralKem.privateKey.zero()
                ratchetKem.privateKey.zero()
            }
        }
    }

    fun abort() {
        if (closed) return
        closed = true
        pending?.let {
            it.dh.zero()
            it.outboundSharedSecret.zero()
        }
        pending = null
        ephemeralDh.privateKey.zero()
        ephemeralKem.privateKey.zero()
        ratchetKem.privateKey.zero()
    }

    fun finish(peer: HybridContribution): HybridPairingResult {
        check(!closed)
        val state = checkNotNull(pending)
        pending = null
        closed = true
        try {
            val peerRole = if (own.role == HybridRole.Host) HybridRole.Joiner else HybridRole.Host
            require(peer.ciphertext.size == 1088 && peer.signature.size == 64)
            require(crypto.verify(trustedPeerSigningKey, contributionMessage(peerRole, state.transcript, peer.ciphertext), peer.signature))
            val incoming = pq.mlkemDecapsulate(ephemeralKem.privateKey, peer.ciphertext)
            try {
                check(incoming.size == 32)
                val host = own.role == HybridRole.Host
                val transcript = crypto.hash(if (host) {
                    frame("wault-pair-v2-finish", state.transcript, state.outboundCiphertext, peer.ciphertext)
                } else {
                    frame("wault-pair-v2-finish", state.transcript, peer.ciphertext, state.outboundCiphertext)
                })
                val material = if (host) state.dh + state.outboundSharedSecret + incoming
                    else state.dh + incoming + state.outboundSharedSecret
                try {
                    val sessionKey = crypto.hkdf(material, transcript, "wault-pair-v2-session".encodeToByteArray(), 32)
                    return HybridPairingResult(
                        crypto, sessionKey, transcript, ratchetKem, state.peerRatchetKem,
                        local.agreement, trustedPeerAgreementKey, host
                    )
                } finally {
                    material.zero()
                }
            } finally {
                incoming.zero()
            }
        } catch (failure: Throwable) {
            ratchetKem.privateKey.zero()
            throw failure
        } finally {
            state.dh.zero()
            state.outboundSharedSecret.zero()
            ephemeralKem.privateKey.zero()
        }
    }

    private fun contributionMessage(role: HybridRole, transcript: ByteArray, ciphertext: ByteArray): ByteArray =
        frame("wault-pair-v2-contribution", byteArrayOf(if (role == HybridRole.Host) 0 else 1), transcript, ciphertext)
}

internal class HybridPairingResult(
    private val crypto: CryptoApi,
    private val sessionKey: ByteArray,
    private val transcript: ByteArray,
    private val ratchetKem: KeyPair,
    private val peerRatchetKem: ByteArray,
    private val ownDh: KeyPair,
    private val peerDh: ByteArray,
    private val host: Boolean
) {
    private var destroyed = false
    private var ratchetInitialized = false
    private var vaultTransferred = false
    private var locallyApproved = false

    fun comparisonCode(): String {
        val code = derive("local-comparison")
        try {
            return code.take(8).joinToString("") { byte ->
                (byte.toInt() and 255).toString(16).padStart(2, '0')
            }
        } finally {
            code.zero()
        }
    }

    fun matchesComparisonCode(entered: String): Boolean {
        if (destroyed) return false
        val normalized = entered.lowercase().filter { it in '0'..'9' || it in 'a'..'f' }
        val expected = comparisonCode().encodeToByteArray()
        val candidate = normalized.encodeToByteArray()
        try {
            return candidate.size == expected.size && crypto.constantTimeEquals(expected, candidate)
        } finally {
            expected.zero()
            candidate.zero()
        }
    }

    fun decideLocalApproval(approved: Boolean) {
        check(!destroyed && !locallyApproved)
        if (approved) {
            locallyApproved = true
        } else {
            destroy()
        }
    }

    fun confirmation(): ByteArray {
        check(locallyApproved)
        return derive(if (host) "confirm-host" else "confirm-joiner")
    }

    fun confirmPeer(proof: ByteArray): Boolean {
        if (!locallyApproved || destroyed) return false
        val expected = derive(if (host) "confirm-joiner" else "confirm-host")
        try {
            val valid = proof.size == 32 && crypto.constantTimeEquals(expected, proof)
            if (!valid) destroy()
            return valid
        } finally {
            expected.zero()
        }
    }

    fun persistentRoot(proof: ByteArray): ByteArray {
        require(confirmPeer(proof))
        return derive("persistent-peer")
    }

    fun receipt(proof: ByteArray): ByteArray {
        require(confirmPeer(proof))
        return derive("joiner-receipt")
    }

    fun initializeRatchet(
        ratchet: DoubleRatchet,
        confirmation: ByteArray
    ): DoubleRatchet.State {
        check(!ratchetInitialized)
        require(confirmPeer(confirmation))
        val root = derive("ratchet-root")
        try {
            val state = ratchet.initSymmetric(
                root, ownDh, peerDh, host,
                KeyPair(ratchetKem.publicKey.copyOf(), ratchetKem.privateKey.copyOf()), peerRatchetKem
            )
            ratchetInitialized = true
            ratchetKem.privateKey.zero()
            finishIfComplete()
            return state
        } catch (failure: Throwable) {
            destroy()
            throw failure
        } finally {
            root.zero()
        }
    }

    fun sealVaultKey(dataKey: ByteArray, generation: Int, proof: ByteArray): ByteArray {
        require(!vaultTransferred && host && generation >= 0 && dataKey.size == 32 && confirmPeer(proof))
        val key = derive("vault-transfer")
        try {
            val nonce = crypto.randomBytes(12)
            val payload = nonce + crypto.aeadSeal(key, nonce, dataKey, vaultTransferContext(generation))
            vaultTransferred = true
            finishIfComplete()
            return payload
        } finally {
            key.zero()
        }
    }

    fun openVaultKey(payload: ByteArray, generation: Int, proof: ByteArray): ByteArray? {
        if (vaultTransferred || host || generation < 0 || payload.size != 60 || !confirmPeer(proof)) return null
        val key = derive("vault-transfer")
        try {
            val nonce = payload.copyOfRange(0, 12)
            val dataKey = crypto.aeadOpen(key, nonce, payload.copyOfRange(12, payload.size), vaultTransferContext(generation))
                ?: return null
            vaultTransferred = true
            finishIfComplete()
            return dataKey
        } finally {
            key.zero()
        }
    }

    private fun vaultTransferContext(generation: Int): ByteArray =
        frame("wault-pair-v2-vault-transfer", transcript, ByteArray(4) { index ->
            (generation ushr (24 - index * 8)).toByte()
        })

    private fun finishIfComplete() {
        if (vaultTransferred && ratchetInitialized) destroy()
    }

    fun destroy() {
        destroyed = true
        sessionKey.zero()
        ratchetKem.privateKey.zero()
    }

    private fun derive(label: String): ByteArray {
        check(!destroyed)
        return crypto.hkdf(sessionKey, transcript, "wault-pair-v2-$label".encodeToByteArray(), 32)
    }
}
