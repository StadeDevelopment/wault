package net.wault.crypto

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertFails
import kotlin.test.assertNull

class CoreProductCompatibilityTest {
    @Test
    fun productProfilePreservesExistingTranscriptAndCiphertext() {
        val current = platformCrypto()
        val legacy = JvmCrypto()
        val secret = ByteArray(32) { it.toByte() }
        val salt = "synthetic salt".encodeToByteArray()
        val context = "synthetic existing context".encodeToByteArray()
        val nonce = ByteArray(12) { 19 }
        assertContentEquals(legacy.hmac(secret, context), current.hmac(secret, context))
        for (selectedSalt in listOf(byteArrayOf(), salt)) {
            assertContentEquals(legacy.hkdf(secret, selectedSalt, context, 96),
                current.hkdf(secret, selectedSalt, context, 96))
        }
        val wire = legacy.aeadSeal(secret, nonce, salt, context)
        assertContentEquals(wire, current.aeadSeal(secret, nonce, salt, context))
        assertContentEquals(salt, current.aeadOpen(secret, nonce, wire, context))
        assertNull(current.aeadOpen(secret, nonce, wire, byteArrayOf()))
        val first = legacy.generateAgreementKeyPair()
        val second = legacy.generateAgreementKeyPair()
        assertContentEquals(legacy.keyAgreement(first.privateKey, second.publicKey),
            current.keyAgreement(first.privateKey, second.publicKey))
        assertFails { current.keyAgreement(first.privateKey, ByteArray(32)) }
    }
    @Test
    fun expandedJvmKeysAndBothSignaturesInteroperate() {
        val transcript = "existing product transcript".encodeToByteArray()
        val current = platformCrypto()
        val legacy = JvmCrypto()
        val ed = legacy.generateSigningKeyPair()
        assertContentEquals(legacy.sign(ed.privateKey, transcript), current.sign(ed.privateKey, transcript))
        val rustEd = current.generateSigningKeyPair()
        kotlin.test.assertTrue(legacy.verify(rustEd.publicKey, transcript, current.sign(rustEd.privateKey, transcript)))
        val currentPq = platformPq()
        val legacyPq = JvmPqCrypto()
        for (key in listOf(legacyPq.generateMlDsaKeyPair(), currentPq.generateMlDsaKeyPair())) {
            kotlin.test.assertTrue(legacyPq.verifyMlDsa(key.publicKey, transcript,
                currentPq.signMlDsa(key.privateKey, key.publicKey, transcript)))
            kotlin.test.assertTrue(currentPq.verifyMlDsa(key.publicKey, transcript,
                legacyPq.signMlDsa(key.privateKey, key.publicKey, transcript)))
            kotlin.test.assertFalse(currentPq.verifyMlDsa(key.publicKey, byteArrayOf(1),
                legacyPq.signMlDsa(key.privateKey, key.publicKey, transcript)))
        }
        for (key in listOf(legacyPq.generateMlKemKeyPair(), currentPq.generateMlKemKeyPair())) {
            val fromRust = currentPq.mlkemEncapsulate(key.publicKey)
            val fromBc = legacyPq.mlkemEncapsulate(key.publicKey)
            assertContentEquals(fromRust.sharedSecret, legacyPq.mlkemDecapsulate(key.privateKey, fromRust.ciphertext))
            assertContentEquals(fromBc.sharedSecret, currentPq.mlkemDecapsulate(key.privateKey, fromBc.ciphertext))
        }
    }

    @Test
    fun coreHashMatchesExistingBlake2bAcrossTheSingleCallLimit() {
        val current = platformCrypto()
        val legacy = JvmCrypto()
        for (size in listOf(0, 1, 1024 * 1024, 1024 * 1024 + 1, 3 * 1024 * 1024 + 17)) {
            val input = ByteArray(size) { (it * 31 + 7).toByte() }
            assertContentEquals(legacy.hash(input), current.hash(input))
        }
    }

    @Test
    fun coreArgon2idMatchesExistingVaultKeyDerivation() {
        val current = platformCrypto()
        val legacy = JvmCrypto()
        val password = "synthetic master password".encodeToByteArray()
        val salt = ByteArray(16) { (it + 3).toByte() }
        val profiles = listOf(
            KdfParams(memoryKib = 64, iterations = 1, parallelism = 1),
            KdfParams(memoryKib = 1024, iterations = 2, parallelism = 4),
            KdfParams.Interactive,
            KdfParams.Balanced,
        )
        for (params in profiles) {
            assertContentEquals(legacy.argon2id(password, salt, params, 32), current.argon2id(password, salt, params, 32))
        }
        assertFails { current.argon2id(password, salt, KdfParams.Interactive, 64) }
        assertFails { current.argon2id(password, salt, KdfParams(memoryKib = 64, iterations = 0, parallelism = 1), 32) }
    }
}
