package net.wault.security

internal const val DEVICE_LABEL_PROPERTY = "net.wault.test.deviceLabel"
private const val MAX_DEVICE_LABEL_LENGTH = 64

internal fun syntheticDeviceLabel(read: (String) -> String? = System::getProperty): String? {
    val value = read(DEVICE_LABEL_PROPERTY) ?: return null
    val valid = value.isNotBlank() && value == value.trim() && value.length <= MAX_DEVICE_LABEL_LENGTH &&
        value.none { it.isISOControl() }
    if (!valid) error("Unsupported value for $DEVICE_LABEL_PROPERTY")
    return value
}

internal fun defaultDeviceLabel(
    read: (String) -> String?,
    hostName: () -> String?
): String =
    syntheticDeviceLabel(read)
        ?: runCatching { hostName() }.getOrNull()
        ?: read("user.name")
        ?: "Desktop"
