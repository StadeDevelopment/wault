package net.wault.sync

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import net.wault.transport.TransportType
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.TimeSource

class TransportReadinessTest {

    @Test
    fun onionOnlyOfferWaitsForTorEvenWhenLanIsAlreadyReady() = runBlocking {
        var torChecks = 0
        val required = advertisedTransportTypes(lanHint = null, onionAddress = "tor://synthetic:7901")
        val ready = awaitTransportReadiness(required, timeoutMillis = 2_000, pollMillis = 5) { type ->
            when (type) {
                TransportType.LAN -> true
                TransportType.TOR -> ++torChecks >= 4
            }
        }
        assertEquals(TransportType.TOR, ready)
        assertEquals(4, torChecks)
    }

    @Test
    fun onionOnlyOfferNeverReportsLanReadinessWhenTorStaysDown() = runBlocking {
        val required = advertisedTransportTypes(lanHint = null, onionAddress = "tor://synthetic:7901")
        val started = TimeSource.Monotonic.markNow()
        val ready = awaitTransportReadiness(required, timeoutMillis = 60, pollMillis = 5) { type -> type == TransportType.LAN }
        assertNull(ready)
        assertTrue(started.elapsedNow().inWholeMilliseconds >= 60)
    }

    @Test
    fun lanOnlyOfferDoesNotWaitForTor() = runBlocking {
        val required = advertisedTransportTypes(lanHint = "lan://synthetic", onionAddress = null)
        assertEquals(setOf(TransportType.LAN), required)
        val ready = awaitTransportReadiness(required, timeoutMillis = 2_000, pollMillis = 5) { type -> type == TransportType.LAN }
        assertEquals(TransportType.LAN, ready)
    }

    @Test
    fun offerWithBothAddressesKeepsAnyReadySemantics() = runBlocking {
        val required = advertisedTransportTypes(lanHint = "lan://synthetic", onionAddress = "tor://synthetic:7901")
        assertEquals(setOf(TransportType.LAN, TransportType.TOR), required)
        assertEquals(TransportType.LAN, awaitTransportReadiness(required, 2_000, 5) { it == TransportType.LAN })
        assertEquals(TransportType.TOR, awaitTransportReadiness(required, 2_000, 5) { it == TransportType.TOR })
    }

    @Test
    fun offerWithoutAddressesReturnsImmediately() = runBlocking {
        val started = TimeSource.Monotonic.markNow()
        assertNull(awaitTransportReadiness(advertisedTransportTypes(null, null), 5_000, 5) { true })
        assertTrue(started.elapsedNow().inWholeMilliseconds < 1_000)
    }

    @Test
    fun torOffersGetTheTorBoundAndLanOffersKeepTheShortBound() {
        assertEquals(TOR_READINESS_TIMEOUT_MS, readinessTimeoutFor(setOf(TransportType.TOR)))
        assertEquals(TOR_READINESS_TIMEOUT_MS, readinessTimeoutFor(setOf(TransportType.LAN, TransportType.TOR)))
        assertEquals(LAN_READINESS_TIMEOUT_MS, readinessTimeoutFor(setOf(TransportType.LAN)))
        assertTrue(TOR_READINESS_TIMEOUT_MS > 60_000)
    }

    @Test
    fun failingReadinessProbeCountsAsNotReady() = runBlocking {
        val ready = awaitTransportReadiness(setOf(TransportType.TOR), 40, 5) { error("synthetic probe failure") }
        assertNull(ready)
    }

    @Test
    fun cancellationStopsTheWait() = runBlocking {
        val waiting = async { awaitTransportReadiness(setOf(TransportType.TOR), 60_000, 5) { false } }
        delay(30)
        waiting.cancelAndJoin()
        assertTrue(waiting.isCancelled)
        val failure = runCatching { waiting.await() }.exceptionOrNull()
        assertTrue(failure is CancellationException)
    }
}
