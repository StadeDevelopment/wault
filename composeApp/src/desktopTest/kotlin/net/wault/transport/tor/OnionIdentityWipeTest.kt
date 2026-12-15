package net.wault.transport.tor

import java.io.File
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class OnionIdentityWipeTest {

    private val syntheticKey = "ED25519-V3:" + "QUJD".repeat(21) + "QQ=="

    private fun <T> inVault(action: (File) -> T): T {
        val root = Files.createTempDirectory("wault-identity-wipe").toFile()
        try {
            return action(root)
        } finally {
            root.deleteRecursively()
        }
    }

    private fun keyFile(root: File) = OnionKeyFile(File(root, "tor/onion.key").toPath(), SyntheticReversibleProtection())

    @Test
    fun anExplicitWipeDestroysTheOnionIdentity() = inVault { root ->
        keyFile(root).create(syntheticKey)
        destroyOnionIdentity(root)
        assertFalse(File(root, "tor/onion.key").exists())
        assertNull(keyFile(root).read())
    }

    @Test
    fun wipingAVaultWithoutAnIdentityIsNotAnError() = inVault { root ->
        destroyOnionIdentity(root)
        assertFalse(File(root, "tor/onion.key").exists())
    }

    @Test
    fun anIdentityThatCannotBeRemovedFailsLoudly() = inVault { root ->
        File(root, "tor/onion.key").mkdirs()
        assertFailsWith<IllegalStateException> { destroyOnionIdentity(root) }
        assertTrue(File(root, "tor/onion.key").exists())
    }

    @Test
    fun aSymbolicLinkIsNeverFollowedOrSilentlyAccepted() = inVault { root ->
        val outside = File(root, "outside.key").apply { writeText(syntheticKey) }
        File(root, "tor").mkdirs()
        Files.createSymbolicLink(File(root, "tor/onion.key").toPath(), outside.toPath())
        assertFailsWith<IllegalStateException> { destroyOnionIdentity(root) }
        assertEquals(syntheticKey, outside.readText())
    }

    @Test
    fun lockingAndRestartingKeepTheIdentity() = inVault { root ->
        keyFile(root).create(syntheticKey)
        assertEquals(syntheticKey, keyFile(root).read())
        assertEquals(syntheticKey, keyFile(root).read())
        assertTrue(File(root, "tor/onion.key").exists())
    }

    @Test
    fun aNewIdentityCanBeCreatedAfterTheWipe() = inVault { root ->
        keyFile(root).create(syntheticKey)
        destroyOnionIdentity(root)
        val replacement = "ED25519-V3:" + "WFla".repeat(21) + "Wg=="
        keyFile(root).create(replacement)
        assertEquals(replacement, keyFile(root).read())
    }
}
