package net.wault.sync

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import java.util.concurrent.Executors
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

class PairingNetworkDispatcherTest {

    private fun threadName(): String = Thread.currentThread().name.substringBefore(" @coroutine#")

    private fun namedSingleThread(name: String) =
        Executors.newSingleThreadExecutor { runnable -> Thread(runnable, name) }.asCoroutineDispatcher()

    @Test
    fun networkWorkLeavesTheCallingUiThread() = runBlocking {
        namedSingleThread("synthetic-ui").use { ui ->
            namedSingleThread("synthetic-network").use { network ->
                val threads = withContext(ui) {
                    val caller = threadName()
                    val worker = runOnNetworkDispatcher(network) { threadName() }
                    caller to worker
                }
                assertEquals("synthetic-ui", threads.first)
                assertEquals("synthetic-network", threads.second)
                assertNotEquals(threads.first, threads.second)
            }
        }
    }

    @Test
    fun failuresReachTheCallerUnchanged() = runBlocking {
        namedSingleThread("synthetic-network").use { network ->
            val failure = runCatching {
                runOnNetworkDispatcher(network) { throw IllegalStateException("synthetic") }
            }.exceptionOrNull()
            assertTrue(failure is IllegalStateException)
        }
    }

    @Test
    fun cancellingTheCallerCancelsNetworkWork() = runBlocking {
        namedSingleThread("synthetic-network").use { network ->
            val started = CompletableDeferred<Unit>()
            val cancelled = CompletableDeferred<Boolean>()
            val job = async {
                runOnNetworkDispatcher(network) {
                    try {
                        started.complete(Unit)
                        awaitCancellation()
                    } catch (error: CancellationException) {
                        cancelled.complete(true)
                        throw error
                    }
                }
            }
            started.await()
            job.cancelAndJoin()
            assertTrue(cancelled.await())
        }
    }
}
