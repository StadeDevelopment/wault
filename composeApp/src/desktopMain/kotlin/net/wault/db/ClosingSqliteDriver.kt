package net.wault.db

import app.cash.sqldelight.Query
import app.cash.sqldelight.driver.jdbc.ConnectionManager
import app.cash.sqldelight.driver.jdbc.JdbcDriver
import java.sql.Connection
import java.sql.DriverManager
import java.util.Properties
import java.util.concurrent.ConcurrentHashMap

internal class ClosingSqliteDriver(
    private val url: String,
    private val properties: Properties = Properties()
) : JdbcDriver() {
    private val transactions = ThreadLocal<ConnectionManager.Transaction>()
    private val threadConnections = ThreadLocal<Connection>()
    private val openConnections = ConcurrentHashMap.newKeySet<Connection>()
    private val listeners = linkedMapOf<String, MutableSet<Query.Listener>>()

    @Volatile
    private var closed = false

    override var transaction: ConnectionManager.Transaction?
        get() = transactions.get()
        set(value) {
            transactions.set(value)
        }

    override fun getConnection(): Connection {
        check(!closed) { "database driver is closed" }
        threadConnections.get()?.takeIf { !it.isClosed }?.let { return it }
        val connection = DriverManager.getConnection(url, properties)
        openConnections.add(connection)
        if (closed) {
            openConnections.remove(connection)
            connection.close()
            error("database driver is closed")
        }
        threadConnections.set(connection)
        return connection
    }

    override fun closeConnection(connection: Connection) {
        check(threadConnections.get() == connection) { "connection does not belong to this thread" }
        if (transaction != null) return
        threadConnections.remove()
        openConnections.remove(connection)
        connection.close()
    }

    override fun beginTransaction(connection: Connection) {
        connection.prepareStatement("BEGIN TRANSACTION").use { it.execute() }
    }

    override fun endTransaction(connection: Connection) {
        connection.prepareStatement("END TRANSACTION").use { it.execute() }
    }

    override fun rollbackTransaction(connection: Connection) {
        connection.prepareStatement("ROLLBACK TRANSACTION").use { it.execute() }
    }

    override fun close() {
        closed = true
        threadConnections.remove()
        val remaining = openConnections.toList()
        openConnections.removeAll(remaining.toSet())
        remaining.forEach { runCatching { it.close() } }
    }

    internal fun openConnectionCount(): Int = openConnections.count { !it.isClosed }

    override fun addListener(vararg queryKeys: String, listener: Query.Listener) {
        synchronized(listeners) {
            queryKeys.forEach { listeners.getOrPut(it) { linkedSetOf() }.add(listener) }
        }
    }

    override fun removeListener(vararg queryKeys: String, listener: Query.Listener) {
        synchronized(listeners) {
            queryKeys.forEach { listeners[it]?.remove(listener) }
        }
    }

    override fun notifyListeners(vararg queryKeys: String) {
        val toNotify = linkedSetOf<Query.Listener>()
        synchronized(listeners) {
            queryKeys.forEach { listeners[it]?.let(toNotify::addAll) }
        }
        toNotify.forEach(Query.Listener::queryResultsChanged)
    }
}
