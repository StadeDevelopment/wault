package net.wault.transport.tor

import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.attribute.PosixFileAttributeView
import java.nio.file.attribute.PosixFilePermissions
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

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
    fun exclusivePublishMovesTheRecordIntoPlaceWithASingleLink() {
        val directory = Files.createTempDirectory("onion-publish-test")
        try {
            val temporary = Files.write(directory.resolve(".onion-a.tmp"), byteArrayOf(1, 2, 3))
            val target = directory.resolve("onion.key")
            publishWithoutReplacing(temporary, target)
            assertFalse(Files.exists(temporary))
            assertContentEquals(byteArrayOf(1, 2, 3), Files.readAllBytes(target))
            if (Files.getFileAttributeView(target, PosixFileAttributeView::class.java) != null) {
                assertEquals(1, Files.getAttribute(target, "unix:nlink"))
            }
        } finally {
            directory.toFile().deleteRecursively()
        }
    }

    @Test
    fun exclusivePublishRefusesExistingTargetsAndDanglingLinks() {
        val directory = Files.createTempDirectory("onion-publish-test")
        try {
            val target = directory.resolve("onion.key")
            Files.write(target, byteArrayOf(9))
            val temporary = Files.write(directory.resolve(".onion-b.tmp"), byteArrayOf(4))
            assertFailsWith<FileAlreadyExistsException> { publishWithoutReplacing(temporary, target) }
            assertContentEquals(byteArrayOf(9), Files.readAllBytes(target))
            assertTrue(Files.exists(temporary))

            val dangling = directory.resolve("dangling.key")
            Files.createSymbolicLink(dangling, directory.resolve("missing"))
            assertFailsWith<FileAlreadyExistsException> { publishWithoutReplacing(temporary, dangling) }
            assertTrue(Files.isSymbolicLink(dangling))
        } finally {
            directory.toFile().deleteRecursively()
        }
    }

    @Test
    fun unprotectedCreateLeavesNoTemporaryRecords() {
        val directory = Files.createTempDirectory("onion-key-test")
        try {
            OnionKeyFile(directory.resolve("onion.key")).create("ED25519-V3:" + "C".repeat(86) + "==")
            val leftovers = Files.list(directory).use { entries ->
                entries.map { it.fileName.toString() }.filter { it.endsWith(".tmp") }.toList()
            }
            assertEquals(emptyList<String>(), leftovers)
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
