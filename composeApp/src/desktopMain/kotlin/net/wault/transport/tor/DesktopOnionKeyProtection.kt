package net.wault.transport.tor

import com.sun.jna.Platform
import com.sun.jna.platform.win32.Crypt32Util
import com.sun.jna.platform.win32.WinCrypt
import net.wault.security.PlatformBindingPurpose
import net.wault.security.pilotPlatformBindingKeySource
import net.wault.security.vaultDirectory

internal fun desktopOnionKeyProtection(): OnionKeyProtection? =
    if (Platform.isWindows()) {
        WindowsOnionKeyProtection
    } else {
        pilotPlatformBindingKeySource(vaultDirectory().toPath(), PlatformBindingPurpose.ONION)?.let {
            PlatformKeyOnionProtection(it, "net.wault.tor.onion.platform.v1".encodeToByteArray())
        }
    }

private object WindowsOnionKeyProtection : OnionKeyProtection {
    private val purpose = "net.wault.tor.onion.dpapi.v1".encodeToByteArray()

    override fun seal(plaintext: ByteArray): ByteArray =
        Crypt32Util.cryptProtectData(plaintext, purpose, WinCrypt.CRYPTPROTECT_UI_FORBIDDEN, null, null)

    override fun open(record: ByteArray): ByteArray =
        Crypt32Util.cryptUnprotectData(record, purpose, WinCrypt.CRYPTPROTECT_UI_FORBIDDEN, null)
}
