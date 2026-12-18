package net.wault.sync

import kotlinx.coroutines.CompletableDeferred

class PairingCodeRelay {
    private val shown = CompletableDeferred<String>()
    var joinerShown: String? = null
        private set
    var hostEntered: String? = null
        private set

    fun joinerDecides(approve: Boolean): suspend (String) -> Boolean = { code ->
        joinerShown = code
        shown.complete(code)
        approve
    }

    val joinerApproves: suspend (String) -> Boolean = joinerDecides(true)

    val hostEntersShownCode: suspend (PairingCodePrompt) -> String? = {
        shown.await().also { hostEntered = it }
    }
}
