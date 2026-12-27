package net.wault.db

import app.cash.sqldelight.Query
import app.cash.sqldelight.driver.jdbc.ConnectionManager
import app.cash.sqldelight.driver.jdbc.JdbcDriver
import java.sql.Connection
import java.sql.DriverManager
import java.sql.SQLException
import java.util.Properties
import java.util.concurrent.ConcurrentHashMap

internal class ClosingSqliteDriver(
    private val url: String,
    private val properties: Properties = Properties(),
    private val connect: (String, Properties) -> Connection = DriverManager::getConnection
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
        val connection = connect(url, properties)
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
        check(threadConnections.get() === connection) { "connection does not belong to this thread" }
        if (transaction != null) return
        threadConnections.remove()
        connection.close()
        openConnections.remove(connection)
    }

    override fun Connection.beginTransaction() {
        try {
            prepareStatement("BEGIN IMMEDIATE TRANSACTION").use { it.execute() }
        } catch (failure: Throwable) {
            transaction = null
            runCatching { closeConnection(this) }.onFailure(failure::addSuppressed)
            throw failure
        }
    }

    override fun Connection.endTransaction() {
        prepareStatement("END TRANSACTION").use { it.execute() }
    }

    override fun Connection.rollbackTransaction() {
        prepareStatement("ROLLBACK TRANSACTION").use { it.execute() }
    }

    override fun close() {
        closed = true
        threadConnections.remove()
        val failures = mutableListOf<Exception>()
        for (connection in openConnections.toList()) {
            try {
                connection.close()
                openConnections.remove(connection)
            } catch (failure: Exception) {
                failures.add(failure)
            }
        }
        if (failures.isNotEmpty()) {
            throw SQLException("${failures.size} database connection(s) could not be closed", failures.first()).also { error ->
                failures.drop(1).forEach(error::addSuppressed)
            }
        }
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
