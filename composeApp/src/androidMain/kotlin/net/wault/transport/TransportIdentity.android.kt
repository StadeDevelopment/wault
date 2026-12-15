package net.wault.transport

import java.io.File
import net.wault.requireAppContext
import net.wault.transport.tor.destroyOnionIdentity

actual fun destroyTransportIdentity() = destroyOnionIdentity(File(requireAppContext().filesDir, "vault"))
