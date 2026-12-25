package net.wault.security

import com.sun.jna.NativeLibrary
import com.sun.jna.NativeLong

private const val HOST_NAME_CAPACITY = 256

internal fun hostName(platform: String, macName: () -> String?, resolvedName: () -> String?): String? =
    if (platform == "macos") macName()?.takeIf { it.isNotBlank() } else resolvedName()

internal fun macHostName(): String? {
    val buffer = ByteArray(HOST_NAME_CAPACITY)
    val length = NativeLong((HOST_NAME_CAPACITY - 1).toLong())
    val status = NativeLibrary.getInstance("c").getFunction("gethostname").invokeInt(arrayOf(buffer, length))
    return if (status == 0) buffer.decodeToString(0, buffer.indexOf(0)) else null
}
