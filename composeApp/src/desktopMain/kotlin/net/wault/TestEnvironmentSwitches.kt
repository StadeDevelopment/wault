package net.wault

import net.wault.security.syntheticDeviceLabel

internal const val LAN_TRANSPORT_PROPERTY = "net.wault.test.lanTransport"

internal fun lanTransportDisabled(read: (String) -> String? = System::getProperty): Boolean =
    when (val value = read(LAN_TRANSPORT_PROPERTY)) {
        null -> false
        "disabled" -> true
        "enabled" -> false
        else -> error("Unsupported value '$value' for $LAN_TRANSPORT_PROPERTY")
    }

internal fun validateTestEnvironmentSwitches(read: (String) -> String? = System::getProperty) {
    lanTransportDisabled(read)
    syntheticDeviceLabel(read)
}
