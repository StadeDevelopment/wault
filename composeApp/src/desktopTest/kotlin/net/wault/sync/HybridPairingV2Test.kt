package net.wault.sync

import net.wault.crypto.CryptoApi
import net.wault.crypto.DoubleRatchet
import net.wault.crypto.platformCrypto
import net.wault.crypto.platformPq
import net.wault.device.LocalDevice
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull

class HybridPairingV2Test {
    private val crypto = platformCrypto()
    private val pq = platformPq()

    private fun device(id: String) = LocalDevice(
        id, id, "test", crypto.generateSigningKeyPair(), crypto.generateAgreementKeyPair()
    )

    private fun pairing(local: LocalDevice, peer: LocalDevice, role: HybridRole) =
        HybridPairingV2(crypto, pq, local, peer.signing.publicKey, peer.agreement.publicKey, role)

    @Test
    fun pairedDevicesStartWithAKemContribution() {
        val host = device("host")
        val joiner = device("joiner")
        val left = pairing(host, joiner, HybridRole.Host)
        val right = pairing(joiner, host, HybridRole.Joiner)
        val leftContribution = left.contribute(right.offer())
        val rightContribution = right.contribute(left.offer())
        val a = left.finish(rightContribution)
        val b = right.finish(leftContribution)
        try {
            assertEquals(a.comparisonCode(), b.comparisonCode())
            a.decideLocalApproval(true)
            b.decideLocalApproval(true)
            val ratchet = DoubleRatchet(crypto, pq)
            val sending = a.initializeRatchet(ratchet, b.confirmation())
            val receiving = b.initializeRatchet(ratchet, a.confirmation())
            assertNotNull(sending.pendingKemCiphertext)
            assertContentEquals("synthetic".encodeToByteArray(), ratchet.decrypt(
                receiving, ratchet.encrypt(sending, "synthetic".encodeToByteArray())
            ))
            assertFailsWith<IllegalStateException> { a.initializeRatchet(ratchet, b.confirmation()) }
        } finally {
            a.destroy()
            b.destroy()
        }
    }

    @Test
    fun vaultTransferRequiresPeerConfirmationAndBindsGeneration() {
        val host = device("host")
        val joiner = device("joiner")
        val left = pairing(host, joiner, HybridRole.Host)
        val right = pairing(joiner, host, HybridRole.Joiner)
        val leftContribution = left.contribute(right.offer())
        val rightContribution = right.contribute(left.offer())
        val a = left.finish(rightContribution)
        val b = right.finish(leftContribution)
        try {
            assertEquals(a.comparisonCode(), b.comparisonCode())
            a.decideLocalApproval(true)
            b.decideLocalApproval(true)
            val syntheticKey = ByteArray(32) { 9 }
            val payload = a.sealVaultKey(syntheticKey, 0, b.confirmation())
            assertNull(b.openVaultKey(payload, 3, a.confirmation()))
            val hostProof = a.confirmation()
            val joinerProof = b.confirmation()
            assertContentEquals(syntheticKey, b.openVaultKey(payload, 0, hostProof))
            assertNull(b.openVaultKey(payload, 0, hostProof))
            a.initializeRatchet(DoubleRatchet(crypto, pq), joinerProof)
            b.initializeRatchet(DoubleRatchet(crypto, pq), hostProof)
            assertFailsWith<IllegalStateException> { a.confirmation() }
            assertFailsWith<IllegalStateException> { b.confirmation() }
        } finally {
            a.destroy()
            b.destroy()
        }
    }

    @Test
    fun peerProofCannotReplaceLocalApprovalAndDeclineIsTerminal() {
        val host = device("host")
        val joiner = device("joiner")
        val left = pairing(host, joiner, HybridRole.Host)
        val right = pairing(joiner, host, HybridRole.Joiner)
        val leftContribution = left.contribute(right.offer())
        val rightContribution = right.contribute(left.offer())
        val a = left.finish(rightContribution)
        val b = right.finish(leftContribution)
        try {
            assertEquals(a.comparisonCode(), b.comparisonCode())
            b.decideLocalApproval(true)
            val proof = b.confirmation()
            assertFalse(a.confirmPeer(proof))
            assertFailsWith<IllegalStateException> { a.confirmation() }
            assertFailsWith<IllegalArgumentException> {
                a.initializeRatchet(DoubleRatchet(crypto, pq), proof)
            }
            assertFailsWith<IllegalArgumentException> { a.sealVaultKey(ByteArray(32), 0, proof) }
            a.decideLocalApproval(false)
            assertFailsWith<IllegalStateException> { a.decideLocalApproval(true) }
            assertFalse(a.confirmPeer(proof))
        } finally {
            a.destroy()
            b.destroy()
        }
    }

    @Test
    fun versionedWireRejectsLegacyVersionWrongTypeAndExtraBytes() {
        val host = device("host")
        val joiner = device("joiner")
        val left = pairing(host, joiner, HybridRole.Host)
        val right = pairing(joiner, host, HybridRole.Joiner)
        try {
            val offer = HybridPairingWire.encodeOffer(right.offer())
            val decoded = assertNotNull(HybridPairingWire.decodeOffer(offer))
            assertContentEquals(offer, HybridPairingWire.encodeOffer(decoded))
            assertNull(HybridPairingWire.decodeOffer(offer + 0.toByte()))
            assertNull(HybridPairingWire.decodeOffer(offer.copyOf(offer.size - 1)))
            val downgraded = offer.copyOf().apply { this[HybridPairingWire.HELLO.lastIndex] = '1'.code.toByte() }
            assertNull(HybridPairingWire.decodeOffer(downgraded))
            val contribution = HybridPairingWire.encodeContribution(left.contribute(decoded))
            assertNull(HybridPairingWire.decodeOffer(contribution))
            assertNull(HybridPairingWire.decodeContribution(offer))
            assertContentEquals(contribution, HybridPairingWire.encodeContribution(
                assertNotNull(HybridPairingWire.decodeContribution(contribution))
            ))
        } finally {
            left.abort()
            right.abort()
        }
    }

    @Test
    fun abortAfterContributionPreventsCompletionAndReplay() {
        val host = device("host")
        val joiner = device("joiner")
        val left = pairing(host, joiner, HybridRole.Host)
        val right = pairing(joiner, host, HybridRole.Joiner)
        left.contribute(right.offer())
        val peer = right.contribute(left.offer())
        try {
            left.abort()
            left.abort()
            assertFailsWith<IllegalStateException> { left.finish(peer) }
            assertFailsWith<IllegalStateException> { left.contribute(right.offer()) }
            assertFailsWith<IllegalStateException> { left.offer() }
        } finally {
            right.abort()
        }
    }

    @Test
    fun invalidPeerProofPermanentlyClosesApprovedSession() {
        val host = device("host")
        val joiner = device("joiner")
        val left = pairing(host, joiner, HybridRole.Host)
        val right = pairing(joiner, host, HybridRole.Joiner)
        val aContribution = left.contribute(right.offer())
        val bContribution = right.contribute(left.offer())
        val a = left.finish(bContribution)
        val b = right.finish(aContribution)
        try {
            a.decideLocalApproval(true)
            b.decideLocalApproval(true)
            assertFalse(a.confirmPeer(a.confirmation()))
            assertFalse(a.confirmPeer(b.confirmation()))
            assertFailsWith<IllegalStateException> { a.confirmation() }
        } finally {
            a.destroy()
            b.destroy()
        }
    }

    @Test
    fun refusesAnIncompatiblePairingVersion() {
        val host = device("host")
        val joiner = device("joiner")
        val left = pairing(host, joiner, HybridRole.Host)
        val right = pairing(joiner, host, HybridRole.Joiner)
        assertFailsWith<IllegalArgumentException> { left.contribute(right.offer().copy(version = 1)) }
    }

    @Test
    fun rejectsModifiedKemOffersAndIncorrectPeerSigningKey() {
        val host = device("host")
        val joiner = device("joiner")
        val other = device("other")
        val mutations: List<(HybridOffer) -> HybridOffer> = listOf(
            { it.copy(ephemeralKem = it.ephemeralKem.copyOf().apply { this[0] = (this[0].toInt() xor 1).toByte() }) },
            { it.copy(ratchetKem = it.ratchetKem.copyOf().apply { this[0] = (this[0].toInt() xor 1).toByte() }) }
        )
        for (mutate in mutations) {
            val left = pairing(host, joiner, HybridRole.Host)
            val right = pairing(joiner, host, HybridRole.Joiner)
            left.contribute(mutate(right.offer()))
            val contribution = right.contribute(left.offer())
            assertFailsWith<IllegalArgumentException> { left.finish(contribution) }
        }
        val left = HybridPairingV2(
            crypto, pq, host, other.signing.publicKey, joiner.agreement.publicKey, HybridRole.Host
        )
        val right = pairing(joiner, host, HybridRole.Joiner)
        left.contribute(right.offer())
        assertFailsWith<IllegalArgumentException> { left.finish(right.contribute(left.offer())) }
    }

    @Test
    fun rejectsReflectedRoleAndNoncontributoryDh() {
        val host = device("host")
        val joiner = device("joiner")
        val left = pairing(host, joiner, HybridRole.Host)
        assertFailsWith<IllegalArgumentException> { left.contribute(left.offer()) }

        val zeroDh = object : CryptoApi by crypto {
            override fun keyAgreement(privateKey: ByteArray, peerPublicKey: ByteArray) = ByteArray(32)
        }
        val zero = HybridPairingV2(
            zeroDh, pq, host, joiner.signing.publicKey, joiner.agreement.publicKey, HybridRole.Host
        )
        val right = pairing(joiner, host, HybridRole.Joiner)
        assertFailsWith<IllegalArgumentException> { zero.contribute(right.offer()) }
    }

    @Test
    fun rejectsContributionFromAnotherAuthenticatedSession() {
        val host = device("host")
        val joiner = device("joiner")
        val left = pairing(host, joiner, HybridRole.Host)
        val right = pairing(joiner, host, HybridRole.Joiner)
        val secondHost = pairing(host, joiner, HybridRole.Host)
        left.contribute(right.offer())
        val contribution = right.contribute(secondHost.offer())
        assertFailsWith<IllegalArgumentException> { left.finish(contribution) }
    }
}
