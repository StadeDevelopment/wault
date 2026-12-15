package net.wault.transport

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

enum class TransportType { TOR, LAN }

data class TransportInfo(
    val type: TransportType,
    val displayName: String,
    val available: Boolean,
    val running: Boolean,
    val message: String = "",
    val bootstrapPercent: Int? = null,
    val bootstrapPhase: String = "",
    val failed: Boolean = false
)

interface Connection {
    val remoteAddress: String
    suspend fun send(frame: ByteArray)
    suspend fun receive(): ByteArray?
    suspend fun close()
}

internal interface LinkBoundConnection : Connection {
    suspend fun authenticatedLinkBinding(): ByteArray
}

internal suspend fun Connection.handshakeLinkBinding(): ByteArray? =
    when {
        this is LinkBoundConnection -> authenticatedLinkBinding()
        remoteAddress.startsWith("lan://") -> throw LinkNegotiationFailed()
        else -> null
    }

interface IncomingConnections {
    suspend fun accept(): Connection?
}

interface TransportPlugin {
    val type: TransportType
    val info: StateFlow<TransportInfo>
    suspend fun start(handler: suspend (Connection) -> Unit)
    suspend fun stop()
    suspend fun connect(address: String): Connection?
    fun selfAddress(): String?
    fun selfAddresses(): List<String> = listOfNotNull(selfAddress())

    suspend fun reload() {}

    suspend fun refreshReachability(): Boolean = false
}

interface DiscoverableTransport {
    fun discoveredPeers(): List<String>
}

interface AnnouncingTransport {
    fun openAnnouncementWindow(durationMillis: Long)
    fun closeAnnouncementWindow()
}

class AnnouncementWindow(private val continuous: Boolean = false, private val elapsedMillis: () -> Long) {
    private var openUntil: Long? = null

    fun open(durationMillis: Long) = synchronized(this) {
        openUntil = if (durationMillis > 0) elapsedMillis() + durationMillis else null
    }

    fun close() = synchronized(this) {
        openUntil = null
    }

    fun isOpen(): Boolean = synchronized(this) {
        if (continuous) return true
        val until = openUntil ?: return false
        if (elapsedMillis() < until) return true
        openUntil = null
        false
    }
}

abstract class BaseTransport(override val type: TransportType, displayName: String) : TransportPlugin {
    protected val state = MutableStateFlow(TransportInfo(type, displayName, available = false, running = false))
    override val info: StateFlow<TransportInfo> = state.asStateFlow()
}

class ConnectionRegistry {
    private val plugins = MutableStateFlow<Map<TransportType, TransportPlugin>>(emptyMap())
    fun register(plugin: TransportPlugin) = registerAll(listOf(plugin))
    internal fun registerAll(entries: List<TransportPlugin>) {
        plugins.update { it + entries.associateBy { plugin -> plugin.type } }
    }
    fun get(type: TransportType): TransportPlugin? = plugins.value[type]
    fun all(): List<TransportPlugin> = plugins.value.values.toList()
}
