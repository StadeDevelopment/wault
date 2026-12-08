package net.wault.sync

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
            assertFailsWith<IllegalArgumentException> { a.initializeRatchet(ratchet, a.confirmation()) }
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
            assertFailsWith<IllegalArgumentException> { a.sealVaultKey(syntheticKey, 2, a.confirmation()) }
            val payload = a.sealVaultKey(syntheticKey, 0, b.confirmation())
            assertNull(b.openVaultKey(payload, 3, a.confirmation()))
            assertNull(b.openVaultKey(payload, 0, b.confirmation()))
            assertContentEquals(syntheticKey, b.openVaultKey(payload, 0, a.confirmation()))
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
    fun refusesAnIncompatiblePairingVersion() {
        val host = device("host")
        val joiner = device("joiner")
        val left = pairing(host, joiner, HybridRole.Host)
        val right = pairing(joiner, host, HybridRole.Joiner)
        assertFailsWith<IllegalArgumentException> { left.contribute(right.offer().copy(version = 1)) }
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
