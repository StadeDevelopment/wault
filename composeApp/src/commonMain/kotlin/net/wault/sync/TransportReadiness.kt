package net.wault.sync

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlin.time.TimeSource
import net.wault.transport.TransportType

internal const val READINESS_POLL_MS = 200L
internal const val LAN_READINESS_TIMEOUT_MS = 5_000L
internal const val TOR_READINESS_TIMEOUT_MS = 120_000L

internal fun advertisedTransportTypes(lanHint: String?, onionAddress: String?): Set<TransportType> =
    buildSet {
        if (lanHint != null) add(TransportType.LAN)
        if (onionAddress != null) add(TransportType.TOR)
    }

internal fun readinessTimeoutFor(required: Set<TransportType>): Long =
    if (TransportType.TOR in required) TOR_READINESS_TIMEOUT_MS else LAN_READINESS_TIMEOUT_MS

internal suspend fun awaitTransportReadiness(
    required: Set<TransportType>,
    timeoutMillis: Long,
    pollMillis: Long = READINESS_POLL_MS,
    isReady: (TransportType) -> Boolean,
): TransportType? {
    if (required.isEmpty()) return null
    val started = TimeSource.Monotonic.markNow()
    while (true) {
        required.firstOrNull { type -> runCatching { isReady(type) }.getOrDefault(false) }?.let { return it }
        if (started.elapsedNow().inWholeMilliseconds >= timeoutMillis) return null
        delay(pollMillis)
    }
}

internal suspend fun <T> runOnNetworkDispatcher(dispatcher: CoroutineDispatcher, block: suspend () -> T): T =
    withContext(dispatcher) { block() }
