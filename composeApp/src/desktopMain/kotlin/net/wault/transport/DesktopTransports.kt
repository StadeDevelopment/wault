package net.wault.transport

internal fun desktopTransportPlugins(
    lanDisabled: Boolean,
    lanTransport: () -> TransportPlugin,
    torTransport: () -> TransportPlugin
): List<TransportPlugin> = listOfNotNull(if (lanDisabled) null else lanTransport(), torTransport())
