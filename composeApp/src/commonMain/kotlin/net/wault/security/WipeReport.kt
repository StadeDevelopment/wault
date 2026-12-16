package net.wault.security

class WipeHooks(
    val clearBiometric: () -> Boolean = { clearBiometricUnlock() },
    val destroyIdentity: () -> Unit = { net.wault.transport.destroyTransportIdentity() }
)

data class KeyMaterialDestruction(val inaccessible: Boolean, val removed: Boolean)

data class WipeReport(
    val keyMaterialInaccessible: Boolean,
    val keyMaterialRemoved: Boolean,
    val biometricCleared: Boolean,
    val identityDestroyed: Boolean,
    val workersStopped: Boolean,
    val databaseCleared: Boolean,
    val databaseFilesRemoved: Boolean,
    val keyMaterialMillis: Long,
    val quiesceMillis: Long,
    val databaseMillis: Long,
    val totalMillis: Long,
    val succeeded: Boolean
)
