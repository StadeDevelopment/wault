package net.wault.transport

import net.wault.lanTransportDisabled
import net.wault.security.vaultDirectory
import net.wault.transport.tor.EmbeddedTorManager
import net.wault.transport.tor.TorBinaryLoader
import net.wault.transport.tor.desktopOnionKeyProtection

actual fun platformTransports(
    nodeId: String,
    settings: TransportSettings
): List<TransportPlugin> {
    val appRoot = vaultDirectory()
    val embedded = EmbeddedTorManager(
        appRoot = appRoot,
        virtualPort = LAN_DEFAULT_PORT,
        layoutProvider = { TorBinaryLoader.prepare(appRoot) },
        onionKeyProtection = desktopOnionKeyProtection()
    )
    return desktopTransportPlugins(
        lanDisabled = lanTransportDisabled(),
        lanTransport = { LanTransport(nodeId = nodeId) },
        torTransport = {
            TorTransport(
                configProvider = { settings.get(TransportType.TOR).config },
                embedded = embedded
            )
        }
    )
}
