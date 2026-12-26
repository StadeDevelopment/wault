package net.wault.folder

import net.wault.item.Folder
import net.wault.item.VaultItem

fun unfiledItems(items: List<VaultItem>, folders: List<Folder>): List<VaultItem> {
    val known = folders.mapTo(HashSet()) { it.id }
    return items.filter { it.folderId == null || it.folderId !in known }
}
