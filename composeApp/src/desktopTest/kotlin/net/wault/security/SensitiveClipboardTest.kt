package net.wault.security

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancel
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals

@OptIn(ExperimentalCoroutinesApi::class)
class SensitiveClipboardTest {

    private var content = ""
    private var enabled = true
    private val marks = mutableListOf<Boolean>()

    private fun clipboard(scope: CoroutineScope) = SensitiveClipboard(
        scope, { enabled },
        write = { value, sensitive -> content = value; marks += sensitive },
        clearIfUnchanged = { if (content == it) content = "" }
    )

    @Test
    fun `a copied secret is cleared after thirty seconds`() = runTest {
        clipboard(this).copy("secret", sensitive = true)
        advanceTimeBy(29_999)
        runCurrent()
        assertEquals("secret", content)
        advanceTimeBy(1)
        runCurrent()
        assertEquals("", content)
        assertEquals(listOf(true), marks)
    }

    @Test
    fun `a second copy starts its own thirty seconds`() = runTest {
        val clipboard = clipboard(this)
        clipboard.copy("first", sensitive = true)
        advanceTimeBy(20_000)
        clipboard.copy("second", sensitive = true)
        advanceTimeBy(20_000)
        runCurrent()
        assertEquals("second", content)
        advanceTimeBy(10_000)
        runCurrent()
        assertEquals("", content)
    }

    @Test
    fun `copying the same secret again extends its time`() = runTest {
        val clipboard = clipboard(this)
        clipboard.copy("same", sensitive = true)
        advanceTimeBy(20_000)
        clipboard.copy("same", sensitive = true)
        advanceTimeBy(20_000)
        runCurrent()
        assertEquals("same", content)
    }

    @Test
    fun `something copied elsewhere is left alone`() = runTest {
        clipboard(this).copy("secret", sensitive = true)
        content = "from another app"
        advanceTimeBy(31_000)
        assertEquals("from another app", content)
    }

    @Test
    fun `the setting and ordinary values keep the clipboard`() = runTest {
        val clipboard = clipboard(this)
        clipboard.copy("name", sensitive = false)
        advanceTimeBy(31_000)
        assertEquals("name", content)
        enabled = false
        clipboard.copy("secret", sensitive = true)
        advanceTimeBy(31_000)
        assertEquals("secret", content)
    }

    @Test
    fun `closing the session clears a secret at once`() = runTest {
        val scope = CoroutineScope(StandardTestDispatcher(testScheduler))
        clipboard(scope).copy("secret", sensitive = true)
        scope.cancel()
        runCurrent()
        assertEquals("", content)
    }
}
