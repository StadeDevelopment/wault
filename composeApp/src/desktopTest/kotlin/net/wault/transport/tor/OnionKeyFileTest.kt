package net.wault.transport.tor

import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.attribute.PosixFileAttributeView
import java.nio.file.attribute.PosixFilePermissions
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull

class OnionKeyFileTest {
    @Test
    fun protectedMigrationKeepsExistingIdentityAndFailsClosedOnCorruption() {
        val directory = Files.createTempDirectory("onion-seal-test")
        try {
            val path = directory.resolve("onion.key")
            val key = "ED25519-V3:" + "A".repeat(86) + "=="
            OnionKeyFile(path).create(key)
            val failing = object : OnionKeyProtection {
                override fun seal(plaintext: ByteArray): ByteArray = error("fixture key unavailable")
                override fun open(record: ByteArray): ByteArray = error("fixture key unavailable")
            }
            assertFailsWith<IllegalStateException> { OnionKeyFile(path, failing).read() }
            assertEquals(key, OnionKeyFile(path).read())

            val fixture = object : OnionKeyProtection {
                private val master = javax.crypto.spec.SecretKeySpec(ByteArray(32) { 19 }, "AES")
                override fun seal(plaintext: ByteArray): ByteArray {
                    val cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(javax.crypto.Cipher.ENCRYPT_MODE, master)
                    return cipher.iv + cipher.doFinal(plaintext)
                }
                override fun open(record: ByteArray): ByteArray {
                    val cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
                    val params = javax.crypto.spec.GCMParameterSpec(128, record, 0, 12)
                    cipher.init(javax.crypto.Cipher.DECRYPT_MODE, master, params)
                    return cipher.doFinal(record, 12, record.size - 12)
                }
            }
            assertEquals(key, OnionKeyFile(path, fixture).read())
            assertEquals(key, OnionKeyFile(path, fixture).read())
            val protected = Files.readAllBytes(path)
            kotlin.test.assertNotEquals(key, protected.toString(Charsets.US_ASCII))
            assertFailsWith<IllegalStateException> { OnionKeyFile(path).read() }
            protected[protected.lastIndex] = (protected.last().toInt() xor 1).toByte()
            Files.write(path, protected)
            assertFailsWith<javax.crypto.AEADBadTagException> { OnionKeyFile(path, fixture).read() }
        } finally {
            directory.toFile().deleteRecursively()
        }
    }

    @Test
    fun atomicCreatePreservesThePreviousKeyAndRestrictsPosixPermissions() {
        val directory = Files.createTempDirectory("onion-key-test")
        try {
            val path = directory.resolve("onion.key")
            val store = OnionKeyFile(path)
            val key = "ED25519-V3:" + "A".repeat(86) + "=="
            assertNull(store.read())
            store.create(key)
            assertFailsWith<FileAlreadyExistsException> { store.create("ED25519-V3:" + "B".repeat(86) + "==") }
            assertEquals(key, store.read())
            if (Files.getFileAttributeView(path, PosixFileAttributeView::class.java) != null) {
                assertEquals(PosixFilePermissions.fromString("rw-------"), Files.getPosixFilePermissions(path))
            }
        } finally {
            directory.toFile().deleteRecursively()
        }
    }
}
