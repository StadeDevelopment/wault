package net.wault.sync

import net.wault.crypto.DoubleRatchet
import net.wault.crypto.platformCrypto
import net.wault.crypto.platformPq
import net.wault.device.LocalDevice
import kotlin.test.Test
import kotlin.test.assertContentEquals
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
