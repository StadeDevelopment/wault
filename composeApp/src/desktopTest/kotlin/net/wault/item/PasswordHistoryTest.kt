package net.wault.item

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import net.wault.sync.SyncNode
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull

class PasswordHistoryTest {

    private val scope = CoroutineScope(Dispatchers.Default)
    private val node = SyncNode("history", scope, AtomicLong(1_000L)).also { it.vault.setup("synthetic master password") }

    @AfterTest
    fun tearDown() {
        node.close()
        scope.cancel()
    }

    private fun edit(id: String, password: String, title: String = "Bank"): ItemContent.Login {
        val draft = ItemDraft(type = ItemType.Login, title = title, username = "user", password = password)
        return assertIs<ItemContent.Login>(assertNotNull(node.items.update(id) { draft.applyTo(it) }).content)
    }

    @Test
    fun `editing a password records the old one`() {
        val item = node.items.create(ItemContent.Login(title = "Bank", username = "user", password = "first"))
        val second = edit(item.id, "second")
        assertEquals(listOf("first"), second.passwordHistory.map { it.password })
        assertEquals(second.passwordChangedAt, second.passwordHistory.first().replacedAt)
        val third = edit(item.id, "third")
        assertEquals(listOf("second", "first"), third.passwordHistory.map { it.password })
        node.items.load()
        assertEquals(third, node.items.byId(item.id)?.content)
    }

    @Test
    fun `editing something else leaves the history alone`() {
        val item = node.items.create(ItemContent.Login(title = "Bank", username = "user", password = "first"))
        val renamed = edit(item.id, "first", title = "Other bank")
        assertEquals(emptyList(), renamed.passwordHistory)
        assertNull(renamed.passwordChangedAt)
    }

    @Test
    fun `an empty password is not recorded and the history stays bounded`() {
        val item = node.items.create(ItemContent.Login(title = "Bank", username = "user"))
        assertEquals(emptyList(), edit(item.id, "p0").passwordHistory)
        val last = (1..25).map { edit(item.id, "p$it") }.last()
        assertEquals((24 downTo 5).map { "p$it" }, last.passwordHistory.map { it.password })
    }

    @Test
    fun `changing a password directly records it once`() {
        val item = node.items.create(ItemContent.Login(title = "Bank", username = "user", password = "first"))
        val changed = assertIs<ItemContent.Login>(assertNotNull(node.items.changePassword(item.id, "second")).content)
        assertEquals(listOf("first"), changed.passwordHistory.map { it.password })
    }
}
