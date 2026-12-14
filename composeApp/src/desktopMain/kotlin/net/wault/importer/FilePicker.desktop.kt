package net.wault.importer

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.awt.FileDialog
import java.awt.Frame
import java.io.File

actual suspend fun pickTextFile(): PickedFile? = withContext(Dispatchers.Main) {
    val dialog = FileDialog(null as Frame?, "Choose an export", FileDialog.LOAD).apply {
        setFilenameFilter { _, name -> name.endsWith(".csv", ignoreCase = true) }
        isVisible = true
    }
    val file = try {
        val directory = dialog.directory ?: return@withContext null
        val name = dialog.file ?: return@withContext null
        File(directory, name)
    } finally {
        dialog.dispose()
    }
    withContext(Dispatchers.IO) {
        if (file.isFile) PickedFile(name = file.name, text = file.readText()) else null
    }
}
