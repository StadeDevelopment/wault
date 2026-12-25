package net.wault.security

import org.junit.Assume.assumeTrue
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class HostNameTest {

    @Test
    fun aMacIsNamedWithoutResolvingItsAddress() {
        var lookups = 0
        assertEquals("Synthetic-Mac.local", hostName("macos", { "Synthetic-Mac.local" }) { lookups++; "resolved.local" })
        assertNull(hostName("macos", { " " }) { lookups++; "resolved.local" })
        assertEquals(0, lookups)
    }

    @Test
    fun otherPlatformsKeepTheResolvedName() {
        for (platform in listOf("windows", "linux")) {
            assertEquals("resolved.example", hostName(platform, { error("synthetic") }) { "resolved.example" })
        }
    }

    @Test
    fun theNativeMacNameIsTheSystemHostName() {
        assumeTrue(platformName() == "macos")
        val expected = ProcessBuilder("/bin/hostname").start().inputStream.bufferedReader().readText().trim()
        assertEquals(expected, macHostName())
    }
}
