package net.wault.sync

internal actual fun <T> withPairingLock(lock: Any, block: () -> T): T = synchronized(lock, block)
