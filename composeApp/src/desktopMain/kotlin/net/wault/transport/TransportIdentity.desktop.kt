package net.wault.transport

import net.wault.security.vaultDirectory
import net.wault.transport.tor.destroyOnionIdentity

actual fun destroyTransportIdentity() = destroyOnionIdentity(vaultDirectory())
