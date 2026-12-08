package net.wault.sync

internal object HybridPairingWire {
    const val HELLO = "WAULT-PAIR/2"
    private const val OFFER = 1
    private const val CONTRIBUTION = 2
    private val prefix = HELLO.encodeToByteArray()
    private val bodyOffset = prefix.size + 1

    fun encodeOffer(offer: HybridOffer): ByteArray {
        require(offer.version == HYBRID_PAIRING_VERSION)
        require(offer.nonce.size == 32 && offer.ephemeralDh.size == 32)
        require(offer.ephemeralKem.size == 1184 && offer.ratchetKem.size == 1184)
        val role = when (offer.role) {
            HybridRole.Host -> 0
            HybridRole.Joiner -> 1
        }
        return prefix + byteArrayOf(OFFER.toByte(), role.toByte()) +
            offer.nonce + offer.ephemeralDh + offer.ephemeralKem + offer.ratchetKem
    }

    fun decodeOffer(frame: ByteArray): HybridOffer? {
        if (!matches(frame, OFFER, 1 + 32 + 32 + 1184 + 1184)) return null
        val role = when (frame[bodyOffset].toInt()) {
            0 -> HybridRole.Host
            1 -> HybridRole.Joiner
            else -> return null
        }
        val start = bodyOffset + 1
        return HybridOffer(
            HYBRID_PAIRING_VERSION,
            role,
            frame.copyOfRange(start, start + 32),
            frame.copyOfRange(start + 32, start + 64),
            frame.copyOfRange(start + 64, start + 1248),
            frame.copyOfRange(start + 1248, frame.size)
        )
    }

    fun encodeContribution(contribution: HybridContribution): ByteArray {
        require(contribution.ciphertext.size == 1088 && contribution.signature.size == 64)
        return prefix + byteArrayOf(CONTRIBUTION.toByte()) + contribution.ciphertext + contribution.signature
    }

    fun decodeContribution(frame: ByteArray): HybridContribution? {
        if (!matches(frame, CONTRIBUTION, 1088 + 64)) return null
        return HybridContribution(
            frame.copyOfRange(bodyOffset, bodyOffset + 1088),
            frame.copyOfRange(bodyOffset + 1088, frame.size)
        )
    }

    private fun matches(frame: ByteArray, kind: Int, size: Int): Boolean =
        frame.size == bodyOffset + size &&
            prefix.indices.all { frame[it] == prefix[it] } &&
            frame[prefix.size].toInt() == kind
}
