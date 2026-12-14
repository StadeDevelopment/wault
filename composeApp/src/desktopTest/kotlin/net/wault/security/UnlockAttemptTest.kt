package net.wault.security

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class UnlockAttemptTest {
    @Test
    fun staleSuccessIsRelockedAndParallelSubmissionRejected() = runBlocking {
        Executors.newSingleThreadExecutor().asCoroutineDispatcher().use { worker ->
            val gate = UnlockAttempt(worker)
            val started = CountDownLatch(1)
            val proceed = CountDownLatch(1)
            val caller = Thread.currentThread()
            var locked = false
            val first = async(start = CoroutineStart.UNDISPATCHED) {
                gate.run({ true }, {
                    assertNotEquals(caller, Thread.currentThread())
                    started.countDown()
                    check(proceed.await(5, TimeUnit.SECONDS))
                    UnlockOutcome.Success
                }, { locked = true }, { error("unexpected wipe") })
            }
            assertTrue(started.await(5, TimeUnit.SECONDS))
            assertTrue(gate.pending)
            assertNull(gate.run({ true }, { error("duplicate unlock") }, {}, {}))
            gate.invalidate()
            proceed.countDown()
            assertNull(first.await())
            assertTrue(locked)
            assertFalse(gate.pending)
        }
    }

    @Test
    fun cancellationCannotDiscardConfirmedDuress() = runBlocking {
        val gate = UnlockAttempt()
        val started = CountDownLatch(1)
        val proceed = CountDownLatch(1)
        var wipes = 0
        val job = async(start = CoroutineStart.UNDISPATCHED) {
            gate.run({ true }, {
                started.countDown()
                check(proceed.await(5, TimeUnit.SECONDS))
                UnlockOutcome.Duress
            }, { error("unexpected success") }, { wipes++ })
        }
        assertTrue(started.await(5, TimeUnit.SECONDS))
        job.cancel()
        proceed.countDown()
        job.cancelAndJoin()
        assertEquals(1, wipes)
        assertFalse(gate.pending)
    }

    @Test
    fun eligibleUnlockReturnsToCallerAndDeniedRequestSkipsKdf() = runBlocking {
        val gate = UnlockAttempt()
        val caller = Thread.currentThread()
        assertNull(gate.run({ false }, { error("denied") }, {}, {}))
        assertEquals<UnlockOutcome?>(UnlockOutcome.Success, gate.run({ true }, {
            assertNotEquals(caller, Thread.currentThread())
            UnlockOutcome.Success
        }, { error("unexpected lock") }, {}))
        assertEquals(caller, Thread.currentThread())
    }
}
