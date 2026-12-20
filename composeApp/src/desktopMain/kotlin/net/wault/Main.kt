package net.wault

import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.DisposableEffect
import net.wault.ui.i18n.getSystemLocale
import net.wault.ui.i18n.localeToStrings
import androidx.compose.material3.Text
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import androidx.compose.ui.window.rememberWindowState
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.DpSize
import net.wault.db.platformDriverFactory
import net.wault.security.createVault
import net.wault.security.installShutdownLock
import net.wault.transport.platformTransports
import net.wault.ui.WaultApp
import kotlinx.coroutines.runBlocking
import java.util.concurrent.atomic.AtomicReference

private fun openContainer(vault: net.wault.security.Vault): AppContainer? = runCatching {
    AppContainer(
        driverFactory = platformDriverFactory(),
        vault = vault,
        transportFactory = { nodeId, settings -> platformTransports(nodeId, settings) }
    )
}.getOrNull()

fun main() {
    validateTestEnvironmentSwitches()
    application {
        val vault = createVault()
        val container = openContainer(vault)
        val current = AtomicReference(container)

        installShutdownLock {
            runCatching { vault.lock() }
            runCatching { runBlocking { current.get()?.close() } }
        }

        Window(
            onCloseRequest = {
                runCatching { runBlocking { current.get()?.close() } }
                exitApplication()
            },
            title = "Wault",
            icon = painterResource("wault_icon.png"),
            state = rememberWindowState(size = DpSize(420.dp, 780.dp))
        ) {
            DisposableEffect(window) {
                val watcher = DesktopLockWatcher(current = { current.get() }).install(window)
                onDispose { watcher.close() }
            }
            if (container == null) {
                MaterialTheme { Text(localeToStrings(getSystemLocale()).vaultDirectoryUnavailable) }
            } else {
                WaultApp(container = container, rebuild = { openContainer(vault).also { current.set(it) } })
            }
        }
    }
}
