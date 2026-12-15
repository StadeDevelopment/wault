package net.wault.security

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.withContext

internal class UnlockAttempt(private val dispatcher: CoroutineDispatcher = Dispatchers.Default) {
    private val mutex = Mutex()
    val pending: Boolean get() = mutex.isLocked

    @Volatile
    private var epoch = Any()

    fun invalidate() {
        epoch = Any()
    }

    suspend fun run(
        allowed: () -> Boolean,
        unlock: () -> UnlockOutcome,
        relock: () -> Unit,
        wipe: suspend () -> Any?
    ): UnlockOutcome? {
        if (!mutex.tryLock()) return null
        val token = epoch
        var result: UnlockOutcome? = null
        var accepted = false
        try {
            withContext(dispatcher) {
                if (token === epoch && allowed()) result = unlock()
            }
            if (result == UnlockOutcome.Duress) return result
            if (token !== epoch || !allowed()) return null
            accepted = true
            return result
        } finally {
            try {
                if (!accepted && result == UnlockOutcome.Success) relock()
                if (result == UnlockOutcome.Duress) withContext(NonCancellable) { wipe() }
            } finally {
                mutex.unlock()
            }
        }
    }
}
