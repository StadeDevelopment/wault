package net.wault.security

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class SensitiveClipboard(
    private val scope: CoroutineScope,
    private val clearsAfterDelay: () -> Boolean,
    private val write: (String, Boolean) -> Unit = ::copyToClipboard,
    private val clearIfUnchanged: (String) -> Unit = ::clearClipboardIfUnchanged
) {
    private val lock = Any()
    private var latest = Any()

    fun copy(value: String, sensitive: Boolean) {
        val copied = Any()
        synchronized(lock) {
            latest = copied
            write(value, sensitive)
        }
        if (!sensitive || !clearsAfterDelay()) return
        scope.launch(start = CoroutineStart.UNDISPATCHED) {
            try {
                delay(ClipboardClear.SECONDS * 1_000L)
            } finally {
                synchronized(lock) { if (latest === copied) clearIfUnchanged(value) }
            }
        }
    }
}
