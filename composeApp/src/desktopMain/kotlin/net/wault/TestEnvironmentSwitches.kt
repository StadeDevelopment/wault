package net.wault

import net.wault.security.syntheticDeviceLabel

internal fun validateTestEnvironmentSwitches(read: (String) -> String? = System::getProperty) {
    syntheticDeviceLabel(read)
}
