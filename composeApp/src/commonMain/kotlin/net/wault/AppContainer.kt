package net.wault

import app.cash.sqldelight.db.SqlDriver
import net.wault.crypto.CryptoApi
import net.wault.crypto.PqCrypto
import net.wault.crypto.platformCrypto
import net.wault.crypto.platformPq
import net.wault.db.DatabaseSchema
import net.wault.db.DatabaseSchemaException
import net.wault.db.DriverFactory
import net.wault.db.WaultDb
import net.wault.device.DeviceManager
import net.wault.device.PAIRING_COMMIT
import net.wault.folder.FolderManager
import net.wault.generator.PasswordGenerator
import net.wault.health.HealthReport
import net.wault.health.VaultHealth
import net.wault.item.ItemCodec
import net.wault.item.ItemManager
import net.wault.importer.ImportPreview
import net.wault.security.AutoLock
import net.wault.security.LockPolicy
import net.wault.security.SecretBox
import net.wault.security.SecretStore
import net.wault.security.SensitiveClipboard
import net.wault.security.UnlockAttempt
import net.wault.security.Vault
import net.wault.security.VaultLockedException
import net.wault.security.VaultRotation
import net.wault.security.KeyMaterialDestruction
import net.wault.security.WipeHooks
import net.wault.security.WipeReport
import net.wault.security.defaultDeviceLabel
import net.wault.security.platformName
import net.wault.sync.DeviceSessions
import net.wault.sync.PairingController
import net.wault.sync.PairingProtocol
import net.wault.sync.PairingService
import net.wault.sync.SyncEngine
import net.wault.sync.SyncService
import net.wault.totp.Totp
import net.wault.transport.ConnectionRegistry
import net.wault.transport.TransportPlugin
import net.wault.transport.TransportSettings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.atomic.AtomicInteger

private const val SHUTDOWN_GRACE_MS = 3_000L
private const val DATABASE_WIPE_DEADLINE_MS = 30_000L
private const val DATABASE_BUSY_RETRY_MS = 50L
private const val EXPIRY_POLL_MS = 15_000L

private class SessionDeadline(val wall: Long, val monotonic: Long)

private val NO_SESSION_DEADLINE = SessionDeadline(LockPolicy.NO_DEADLINE, LockPolicy.NO_DEADLINE)

class AppContainer(
    driverFactory: DriverFactory,
    val vault: Vault,
    private val clock: () -> Long = { currentTimeMillis() },
    transportFactory: (String, TransportSettings) -> List<TransportPlugin> = { _, _ -> emptyList() },
    private val wipeHooks: WipeHooks = WipeHooks(),
    private val monotonicClock: () -> Long = { monotonicMillis() }
) {
    val crypto: CryptoApi = platformCrypto()
    val pq: PqCrypto = platformPq()

    val db: WaultDb
    private val driver: SqlDriver

    @Volatile
    var keyFileLost = false
        private set

    init {
        val createdDriver = driverFactory.create(vault.databasePath())
        try {
            DatabaseSchema.requireCompatible(createdDriver)
        } catch (error: DatabaseSchemaException) {
            runCatching { createdDriver.close() }
            throw error
        }
        driver = createdDriver
        db = WaultDb(createdDriver)
        try {
            keyFileLost = !vault.isInitialized() && !vault.wipeWasInterrupted() && holdsRecords()
            if (vault.isInitialized()) vault.forgetInterruptedWipe()
            else if (!keyFileLost) startClean()
            val marker = db.waultDbQueries.getKv(PAIRING_COMMIT).executeAsOneOrNull()
            vault.recoverPairedDataKey(marker)
            if (marker != null) db.waultDbQueries.deleteKv(PAIRING_COMMIT)
        } catch (failure: Exception) {
            runCatching { createdDriver.close() }
            throw failure
        }
    }

    val codec = ItemCodec(crypto)
    val secretBox = SecretBox(crypto, vault)
    val secrets = SecretStore(db, vault)
    val preferences = net.wault.ui.AppPreferences(db)
    val devices = DeviceManager(db, crypto, secretBox, platformName(), defaultDeviceLabel(), clock)

    private val deviceId: () -> String = { devices.localDevice().id }

    val items = ItemManager(db, crypto, vault, codec, deviceId, clock)
    val folders = FolderManager(db, crypto, vault, codec, deviceId, clock)
    val generator = PasswordGenerator(crypto)
    val totp = Totp(crypto)
    val pairing = PairingService(crypto)
    val sessions = DeviceSessions(db, crypto, pq, devices, secretBox, clock)
    val engine = SyncEngine(db, crypto, items, folders, clock)
    val rotation = VaultRotation(db, vault, codec, secretBox)

    val transportSettings = TransportSettings(db)
    val transports = ConnectionRegistry()

    val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default + backgroundFailures)

    val clipboard = SensitiveClipboard(appScope, { runCatching { secrets.isClipboardClearEnabled() }.getOrDefault(true) })

    internal val unlockAttempt = UnlockAttempt()
    private val uiWork = Mutex()
    private val wipeLock = Mutex()
    @Volatile
    private var settingUp = false
    @Volatile
    private var setupEpoch = Any()
    internal val credentialsPending: Boolean get() = settingUp || unlockAttempt.pending
    @Volatile
    private var uiEpoch = Any()

    internal suspend fun <T> inSession(
        dispatcher: CoroutineDispatcher = Dispatchers.IO,
        block: () -> T
    ): T? {
        val epoch = uiEpoch
        fun valid() = epoch === uiEpoch && !lockRequested.value && isSessionValid()
        if (!valid()) return null
        val result = uiWork.withLock {
            withContext(dispatcher) {
                vault.withOpenSession { if (valid()) block() else null }
            }
        }
        return if (valid()) result else null
    }

    internal suspend fun setupVault(password: String): net.wault.security.SetupOutcome? {
        val epoch = setupEpoch
        return uiWork.withLock {
            settingUp = true
            var created = false
            var accepted = false
            try {
                val outcome = withContext(Dispatchers.Default) {
                    if (isClosed || epoch !== setupEpoch || !isAppInForeground.value || vault.isInitialized()) null
                    else {
                        if (keyFileLost) {
                            check(vault.keepDatabaseCopy()) { "encrypted records could not be kept" }
                            startClean()
                            keyFileLost = false
                        }
                        secrets.setRecoveryKeyPending(true)
                        vault.setup(password).also { created = true }
                    }
                }
                accepted = !isClosed && epoch === setupEpoch && isAppInForeground.value && vault.isUnlocked()
                if (accepted) outcome else null
            } finally {
                if (created && !accepted) vault.lock()
                settingUp = false
            }
        }
    }

    internal suspend fun pendingRecoveryKey(openedWithRecoveryKey: Boolean = false): String? = uiWork.withLock {
        withContext(Dispatchers.IO) {
            if (openedWithRecoveryKey) secrets.setRecoveryKeyPending(false)
            if (!secrets.isRecoveryKeyPending()) null
            else vault.issueRecoveryKey().also { if (it == null) secrets.setRecoveryKeyPending(false) }
        }
    }

    internal suspend fun isRecoveryKeyReminderDue(): Boolean = uiWork.withLock {
        withContext(Dispatchers.IO) {
            !isClosed && vault.isUnlocked() && !secrets.hasRecoveryKeyState() && devices.peers().isNotEmpty()
        }
    }

    internal suspend fun createRecoveryKey(): String? {
        uiWork.withLock {
            withContext(Dispatchers.IO) {
                if (!vault.isUnlocked()) throw VaultLockedException()
                secrets.setRecoveryKeyPending(true)
            }
        }
        return pendingRecoveryKey()
    }

    internal suspend fun recoveryKeyIsKnown() = uiWork.withLock {
        withContext(Dispatchers.IO) {
            if (!isClosed) secrets.setRecoveryKeyPending(false)
        }
    }

    internal suspend fun recoveryKeyShown() {
        isAppInForeground.first { it }
        uiWork.withLock {
            withContext(Dispatchers.IO) {
                if (!isClosed) secrets.setRecoveryKeyPending(false)
            }
        }
    }

    private fun startClean() {
        vault.destroyKeyMaterial()
        clearRows()
        runCatching { wipeHooks.clearBiometric() }
        runCatching { wipeHooks.destroyIdentity() }
        vault.forgetInterruptedWipe()
    }

    private fun holdsRecords(): Boolean =
        db.waultDbQueries.selectAllItemsIncludingDeleted().executeAsList().isNotEmpty() ||
            db.waultDbQueries.selectAllFolders().executeAsList().isNotEmpty()

    internal suspend fun changeMasterPassword(current: String, new: String): Boolean? =
        inSession(Dispatchers.Default) { secrets.changeMasterPassword(current, new).also { if (it) forgetBiometric() } }

    internal suspend fun resetMasterPassword(new: String): Boolean? =
        inSession(Dispatchers.Default) { secrets.resetMasterPassword(new).also { if (it) forgetBiometric() } }

    private fun forgetBiometric() {
        runCatching { wipeHooks.clearBiometric() }
        secrets.setBiometricEnabled(false)
    }

    private fun syncPermitted() = !isClosed && !lockRequested.value && !credentialsPending &&
        vault.isUnlocked() && secrets.isSyncEnabled()

    val sync = SyncService(
        transports = transports,
        settings = transportSettings,
        devices = devices,
        sessions = sessions,
        engine = engine,
        vault = vault,
        rotation = rotation,
        scope = appScope,
        isEnabled = ::syncPermitted,
        clock = clock
    )

    val pairingProtocol = PairingProtocol(pairing, devices, vault, rotation) { items.items.value.size }

    val pairingController = PairingController(
        protocol = pairingProtocol,
        pairing = pairing,
        devices = devices,
        vault = vault,
        transports = transports,
        sync = sync
    )

    private val buildTransports = transportFactory

    val isAppInForeground = MutableStateFlow(true)
    val pendingAutofillQuery = MutableStateFlow<String?>(null)

    val lockRequested = MutableStateFlow(false)

    private val sessionState = Any()
    private val locksInProgress = AtomicInteger()

    @Volatile
    private var sessionDeadline: SessionDeadline = NO_SESSION_DEADLINE

    @Volatile
    private var lastActivityWall: Long = clock()

    @Volatile
    private var lastActivityMonotonic: Long = monotonicClock()

    @Volatile
    private var externalFlowDepth: Int = 0

    private var startedScreens = 0

    private var expiryJob: Job? = null

    fun beginExternalFlow() {
        externalFlowDepth += 1
    }

    fun endExternalFlow() {
        if (externalFlowDepth > 0) externalFlowDepth -= 1
    }

    fun lockNow() {
        locksInProgress.incrementAndGet()
        try {
            uiEpoch = Any()
            setupEpoch = Any()
            unlockAttempt.invalidate()
            lockRequested.value = true
            runCatching { vault.lock() }
            finishLock()
        } finally {
            locksInProgress.decrementAndGet()
        }
    }

    private fun finishLock() = synchronized(sessionState) {
        if (!vault.isUnlocked()) {
            lockRequested.value = true
            clearDeadline()
        }
    }

    fun onScreenStarted() {
        startedScreens += 1
        onEnterForeground()
    }

    fun onScreenStopped() {
        startedScreens = (startedScreens - 1).coerceAtLeast(0)
        if (startedScreens == 0) onEnterBackground()
    }

    fun onEnterBackground() {
        isAppInForeground.value = false
        setupEpoch = Any()
        unlockAttempt.invalidate()
        if (!vault.isUnlocked()) return

        val timeout = autoLockSeconds()
        if (LockPolicy.locksOnBackground(timeout)) {
            if (externalFlowDepth == 0) lockNow()
            return
        }

        armDeadline(timeout)
    }

    fun onEnterForeground() {
        isAppInForeground.value = true
        expiryJob?.cancel()
        expiryJob = null
        if (!vault.isUnlocked()) return

        if (deadlinePassed()) {
            lockNow()
            return
        }
        sessionDeadline = NO_SESSION_DEADLINE
    }

    fun onUserActivity() {
        lastActivityWall = clock()
        lastActivityMonotonic = monotonicClock()
    }

    fun checkIdle(): Boolean {
        if (isClosed || !isAppInForeground.value) return false
        if (!runCatching { vault.isUnlocked() }.getOrDefault(false)) return false
        val timeout = autoLockSeconds()
        if (timeout <= 0) return false
        val idle = LockPolicy.isExpired(clock(), LockPolicy.deadlineFrom(lastActivityWall, timeout)) ||
            LockPolicy.isExpired(monotonicClock(), LockPolicy.deadlineFrom(lastActivityMonotonic, timeout))
        if (!idle) return false
        lockNow()
        return true
    }

    fun isSessionValid(): Boolean {
        if (isClosed || credentialsPending) return false
        if (!runCatching { vault.isUnlocked() }.getOrDefault(false)) return false
        if (deadlinePassed()) {
            lockNow()
            return false
        }
        return locksInProgress.get() == 0
    }

    fun touchSession() {
        if (!isSessionValid()) return
        if (isAppInForeground.value) return

        val timeout = autoLockSeconds()
        if (LockPolicy.locksOnBackground(timeout)) return

        armDeadline(timeout)
    }

    fun sessionDeadlineMillis(): Long = sessionDeadline.wall

    private fun clearDeadline() {
        sessionDeadline = NO_SESSION_DEADLINE
        expiryJob?.cancel()
        expiryJob = null
    }

    private fun armDeadline(timeout: Int) = synchronized(sessionState) {
        sessionDeadline = SessionDeadline(
            wall = LockPolicy.deadlineFrom(clock(), timeout),
            monotonic = LockPolicy.deadlineFrom(monotonicClock(), timeout)
        )
        scheduleExpiry()
    }

    private fun deadlinePassed(): Boolean {
        val deadline = sessionDeadline
        return LockPolicy.isExpired(clock(), deadline.wall) || LockPolicy.isExpired(monotonicClock(), deadline.monotonic)
    }

    private fun remainingMillis(): Long {
        val deadline = sessionDeadline
        val wallLeft = if (deadline.wall == LockPolicy.NO_DEADLINE) Long.MAX_VALUE else deadline.wall - clock()
        val monotonicLeft = if (deadline.monotonic == LockPolicy.NO_DEADLINE) Long.MAX_VALUE else deadline.monotonic - monotonicClock()
        return minOf(wallLeft, monotonicLeft)
    }

    private fun scheduleExpiry() {
        expiryJob?.cancel()
        if (sessionDeadline.wall == LockPolicy.NO_DEADLINE && sessionDeadline.monotonic == LockPolicy.NO_DEADLINE) {
            expiryJob = null
            return
        }
        expiryJob = appScope.launch {
            while (true) {
                val wait = remainingMillis()
                if (wait <= 0) break
                delay(minOf(wait, EXPIRY_POLL_MS))
            }
            if (!isAppInForeground.value && deadlinePassed()) {
                lockNow()
            }
        }
    }

    private fun autoLockSeconds(): Int =
        runCatching { secrets.autoLockSeconds() }.getOrDefault(AutoLock.IMMEDIATE)

    @Volatile
    var isClosed = false
        private set

    internal suspend fun biometricEnabled(): Boolean = uiWork.withLock {
        withContext(Dispatchers.IO) {
            !isClosed && secrets.isBiometricEnabled() && net.wault.security.hasBiometricSecret()
        }
    }

    internal suspend fun invalidateBiometric() = uiWork.withLock {
        withContext(Dispatchers.IO) {
            if (!isClosed) secrets.setBiometricEnabled(false)
        }
    }

    suspend fun onUnlocked() {
        val syncEnabled = inSession {
            runCatching { rotation.resumeIfPending() }
            devices.load()
            folders.load()
            items.load()
            if (transports.all().isEmpty()) {
                transports.registerAll(buildTransports(deviceId(), transportSettings))
            }
            secrets.isSyncEnabled()
        }
        if (syncEnabled == true) {
            runCatching { sync.start() }
        }
    }

    suspend fun onLocked() {
        runCatching { sync.stop() }
    }

    fun onUnlockedByUser() {
        synchronized(sessionState) {
            lockRequested.value = false
            clearDeadline()
        }
        onUserActivity()
    }

    fun importTotpCodes(codes: List<net.wault.totp.ImportedCode>): Int {
        codes.forEach { imported ->
            items.create(
                content = net.wault.item.ItemContent.Authenticator(
                    title = imported.label,
                    secret = imported.secret
                )
            )
        }
        items.load()
        return codes.size
    }

    fun health(): HealthReport = VaultHealth.analyze(items.items.value, clock())

    fun applyImport(preview: ImportPreview): Int {
        val existing = folders.folders.value.associateBy { it.name.lowercase() }
        val resolved = HashMap<String, String>()
        preview.folderNames.forEach { name ->
            val key = name.lowercase()
            resolved[key] = existing[key]?.id ?: folders.create(name).id
        }
        preview.items.forEach { imported ->
            items.create(
                content = imported.content,
                folderId = imported.folderName?.let { resolved[it.lowercase()] },
                favorite = imported.favorite
            )
        }
        folders.load()
        items.load()
        return preview.items.size
    }

    suspend fun revokeDevice(deviceId: String): net.wault.security.RotationReport? {
        val report = withContext(Dispatchers.IO) {
            uiWork.withLock {
                if (!isSessionValid() || lockRequested.value) return@withLock null
                devices.revoke(deviceId)
                runCatching { sessions.forget(deviceId) }
                vault.withOpenSession {
                    val result = runCatching { rotation.rotate() }.getOrNull()
                    items.load()
                    result
                }
            }
        }
        if (report != null && report.succeeded) {
            runCatching { sync.syncNow() }
        }
        return report
    }

    suspend fun wipeAllData(): WipeReport = withContext(NonCancellable) {
        wipeLock.withLock {
            val started = monotonicMillis()
            isClosed = true
            uiEpoch = Any()
            setupEpoch = Any()
            unlockAttempt.invalidate()
            val key = withContext(Dispatchers.IO) {
                runCatching { vault.destroyKeyMaterial() }.getOrDefault(KeyMaterialDestruction(inaccessible = false, removed = false))
            }
            val keyDone = monotonicMillis()
            val biometricCleared = withContext(Dispatchers.IO) { runCatching { wipeHooks.clearBiometric() }.getOrDefault(false) }
            withContext(Dispatchers.IO) { runCatching { wipeHooks.destroyIdentity() } }
            val workersStopped = withContext(Dispatchers.IO) { quiesceWithin(SHUTDOWN_GRACE_MS) }
            val quiesced = monotonicMillis()
            val identityDestroyed = withContext(Dispatchers.IO) { runCatching { wipeHooks.destroyIdentity() }.isSuccess }
            val databaseCleared = withContext(Dispatchers.IO) { clearDatabase(monotonicMillis() + DATABASE_WIPE_DEADLINE_MS) }
            val databaseClosed = withContext(Dispatchers.IO) { runCatching { driver.close() }.isSuccess }
            val wipedFiles = databaseClosed && withContext(Dispatchers.IO) { runCatching { vault.wipe() }.getOrDefault(false) }
            val databaseDone = monotonicMillis()
            val identityStillGone = withContext(Dispatchers.IO) { runCatching { wipeHooks.destroyIdentity() }.isSuccess }
            val filesRemoved = wipedFiles && !vault.databaseFilesRemain()
            val keyRemoved = key.removed && !vault.keyMaterialRemains()
            WipeReport(
                keyMaterialInaccessible = key.inaccessible,
                keyMaterialRemoved = keyRemoved,
                biometricCleared = biometricCleared,
                identityDestroyed = identityDestroyed && identityStillGone,
                workersStopped = workersStopped,
                databaseCleared = databaseCleared,
                databaseFilesRemoved = filesRemoved,
                keyMaterialMillis = keyDone - started,
                quiesceMillis = quiesced - keyDone,
                databaseMillis = databaseDone - quiesced,
                totalMillis = monotonicMillis() - started,
                succeeded = key.inaccessible && keyRemoved && biometricCleared && identityDestroyed && identityStillGone &&
                    workersStopped && databaseCleared && filesRemoved
            )
        }
    }

    private suspend fun quiesceWithin(graceMillis: Long): Boolean {
        val syncStopped = finishedWithin(graceMillis) {
            uiWork.withLock { Unit }
            sync.stop()
        }
        val job = appScope.coroutineContext[Job]
        job?.cancel()
        val jobsStopped = finishedWithin(graceMillis) {
            job?.join()
            true
        }
        return syncStopped && jobsStopped
    }

    private suspend fun finishedWithin(graceMillis: Long, work: suspend () -> Boolean): Boolean {
        val started = monotonicMillis()
        val outcome = try {
            withTimeoutOrNull(graceMillis) { work() }
        } catch (cancelled: CancellationException) {
            null
        } catch (failure: Exception) {
            null
        }
        return outcome == true && monotonicMillis() - started < graceMillis
    }

    private fun clearDatabase(deadline: Long): Boolean {
        while (true) {
            val outcome = runCatching { clearRows() }
            if (outcome.isSuccess) return true
            val error = outcome.exceptionOrNull()
            if (!isBusy(error) || monotonicMillis() >= deadline) return false
            Thread.sleep(DATABASE_BUSY_RETRY_MS)
        }
    }

    private fun isBusy(error: Throwable?): Boolean = generateSequence(error) { it.cause }.any { cause ->
        val message = cause.message.orEmpty()
        message.contains("SQLITE_BUSY") || message.contains("database is locked") ||
            cause::class.simpleName == "SQLiteDatabaseLockedException"
    }

    private fun clearRows() {
        db.waultDbQueries.transaction {
            db.waultDbQueries.wipeItems()
            db.waultDbQueries.wipeFolders()
            db.waultDbQueries.wipeDevices()
            db.waultDbQueries.wipeRatchetSessions()
            db.waultDbQueries.wipeOutbox()
            db.waultDbQueries.wipeProcessedEnvelope()
            db.waultDbQueries.wipeSyncCursors()
            db.waultDbQueries.wipeKeyValue()
            db.waultDbQueries.wipeTransportConfig()
        }
    }

    suspend fun close() {
        if (isClosed) return
        isClosed = true
        uiEpoch = Any()
        setupEpoch = Any()
        unlockAttempt.invalidate()
        quiesce()
        runCatching { vault.lock() }
        runCatching { driver.close() }
    }

    private suspend fun quiesce() {
        uiWork.withLock { Unit }
        runCatching { sync.stop() }
        val job = appScope.coroutineContext[Job]
        job?.cancel()
        runCatching { withTimeoutOrNull(SHUTDOWN_GRACE_MS) { job?.join() } }
    }
}

expect fun currentTimeMillis(): Long

internal fun monotonicMillis(): Long = MONOTONIC_ORIGIN.elapsedNow().inWholeMilliseconds

private val MONOTONIC_ORIGIN = kotlin.time.TimeSource.Monotonic.markNow()
