package net.wault.sync

import net.wault.crypto.CryptoApi
import net.wault.crypto.zero
import net.wault.device.LocalDevice
import net.wault.device.PeerDevice
import net.wault.transport.Connection
import net.wault.transport.handshakeLinkBinding

internal class SyncPeerAuth(private val crypto: CryptoApi) {
    suspend fun initiate(connection: Connection, local: LocalDevice, peer: PeerDevice): Channel? {
        val context = linkContext(connection)
        val key = crypto.generateAgreementKeyPair()
        try {
            val first = PREFIX + identity(local.id) + key.publicKey
            connection.send(first)
            val challenge = connection.receive()?.takeIf { it.size == CHALLENGE_SIZE } ?: return null
            val transcript = first + identity(peer.id) + challenge + context
            connection.send(crypto.sign(local.signing.privateKey, proof(transcript, true)))
            val signature = connection.receive()?.takeIf { it.size == SIGNATURE_SIZE } ?: return null
            if (!crypto.verify(peer.signingKey, proof(transcript, false), signature)) return null
            return channel(key.privateKey, challenge.copyOfRange(0, KEY_SIZE), transcript, peer.id, true)
        } finally {
            key.privateKey.zero()
        }
    }

    suspend fun respond(connection: Connection, first: ByteArray, local: LocalDevice, peer: PeerDevice): Channel? {
        if (claimedPeer(first) != peer.id) return null
        val key = crypto.generateAgreementKeyPair()
        try {
            val challenge = key.publicKey + crypto.randomBytes(KEY_SIZE)
            val transcript = first + identity(local.id) + challenge + linkContext(connection)
            connection.send(challenge)
            val signature = connection.receive()?.takeIf { it.size == SIGNATURE_SIZE } ?: return null
            if (!crypto.verify(peer.signingKey, proof(transcript, true), signature)) return null
            val channel = channel(key.privateKey, first.copyOfRange(first.size - KEY_SIZE, first.size), transcript, peer.id, false)
                ?: return null
            try {
                connection.send(crypto.sign(local.signing.privateKey, proof(transcript, false)))
                return channel
            } catch (failure: Throwable) {
                channel.close()
                throw failure
            }
        } finally {
            key.privateKey.zero()
        }
    }

    private fun channel(secret: ByteArray, remote: ByteArray, transcript: ByteArray, peerId: String, initiator: Boolean): Channel? {
        val shared = runCatching { crypto.keyAgreement(secret, remote) }.getOrNull() ?: return null
        try {
            if (shared.size != KEY_SIZE || shared.all { it == 0.toByte() }) return null
            val hash = crypto.hash(transcript)
            val key = crypto.hkdf(shared, hash, "wault-sync-v2-metadata".encodeToByteArray(), KEY_SIZE)
            return Channel(crypto, key, hash, peerId, initiator)
        } finally {
            shared.zero()
        }
    }

    private suspend fun linkContext(connection: Connection): ByteArray {
        val binding = connection.handshakeLinkBinding() ?: return byteArrayOf()
        require(binding.size == 32)
        return "wault-lan-auth-v1".encodeToByteArray() + binding
    }

    private fun proof(transcript: ByteArray, initiator: Boolean): ByteArray =
        PROOF_DOMAIN + byteArrayOf(if (initiator) 1 else 2) + transcript

    internal class Channel(
        private val crypto: CryptoApi,
        private val key: ByteArray,
        private val transcript: ByteArray,
        val peerId: String,
        private val initiator: Boolean
    ) {
        private var used = false

        suspend fun exchangeAddresses(connection: Connection, local: ByteArray): ByteArray? {
            check(!used)
            used = true
            if (local.size > MAX_METADATA) return null
            connection.send(crypto.aeadSeal(key, nonce(initiator), local, transcript))
            val sealed = connection.receive()?.takeIf { it.size in 16..MAX_METADATA + 16 } ?: return null
            return crypto.aeadOpen(key, nonce(!initiator), sealed, transcript)
        }

        fun close() {
            used = true
            key.zero()
        }

        private fun nonce(senderInitiator: Boolean): ByteArray = ByteArray(12).apply {
            this[0] = if (senderInitiator) 1 else 2
        }
    }

    companion object {
        private val PREFIX = "WAULT-SYNC/2".encodeToByteArray()
        private val PROOF_DOMAIN = "wault-sync-v2-peer-proof".encodeToByteArray()
        private const val KEY_SIZE = 32
        private const val SIGNATURE_SIZE = 64
        private const val CHALLENGE_SIZE = KEY_SIZE * 2
        private const val MAX_METADATA = 4096

        fun claimedPeer(first: ByteArray): String? {
            if (first.size !in PREFIX.size + KEY_SIZE + 2..PREFIX.size + KEY_SIZE + 129) return null
            if (!PREFIX.indices.all { first[it] == PREFIX[it] }) return null
            val length = first[PREFIX.size].toInt() and 255
            if (first.size != PREFIX.size + 1 + length + KEY_SIZE) return null
            val text = first.copyOfRange(PREFIX.size + 1, first.size - KEY_SIZE).decodeToString()
            return text.takeIf { validId(it) }
        }

        private fun identity(id: String): ByteArray {
            require(validId(id))
            return byteArrayOf(id.length.toByte()) + id.encodeToByteArray()
        }

        private fun validId(id: String): Boolean = id.length in 1..128 &&
            id.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '_' || it == '-' }
    }
}
