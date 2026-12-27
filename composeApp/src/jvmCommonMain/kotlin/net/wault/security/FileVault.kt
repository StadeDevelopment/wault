package net.wault.security

import net.wault.crypto.CryptoApi
import net.wault.crypto.KdfParams
import net.wault.crypto.base32ToBytes
import net.wault.crypto.hexToBytes
import net.wault.crypto.toBase32
import net.wault.crypto.toHex
import net.wault.crypto.zero
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.io.RandomAccessFile
import java.nio.file.Files
import java.nio.file.StandardCopyOption

private const val META_VERSION = 1
private const val SALT_LEN = 16
private const val NONCE_LEN = 12
private const val DEK_LEN = 32
private const val KEK_LEN = 32
private const val RECOVERY_LEN = 20
private const val LOCKOUT_THRESHOLD = 5
private const val KEY_COPY_PREFIX = ".wault-meta-"
private const val SINGLE_WRITE_LIMIT = 1L shl 20
private const val KEY_COPY_SUFFIX = ".tmp"
private const val KEPT_DATABASE_PREFIX = "wault-kept-"
private val VERIFIER_PLAINTEXT = "WAULT-VERIFY-01".encodeToByteArray()
private val DURESS_PLAINTEXT = "WAULT-DURESS-01".encodeToByteArray()
private val RECOVERY_INFO = "wault.recovery.v1".encodeToByteArray()

@Serializable
private data class SealedBlob(val nonce: String, val ciphertext: String)

@Serializable
private data class KdfConfig(
    val algorithm: String = "argon2id",
    val memoryKib: Int,
    val iterations: Int,
    val parallelism: Int,
    val salt: String
) {
    fun params(): KdfParams = KdfParams(memoryKib, iterations, parallelism)
}

@Serializable
private data class Policy(
    var autoLockSeconds: Int = AutoLock.IMMEDIATE,
    var clipboardClear: Boolean = true,
    var screenshotBlocking: Boolean = true
)

@Serializable
private data class LockState(
    var failedAttempts: Int = 0,
    var lockoutUntilMillis: Long = 0L
)

@Serializable
private data class VaultMeta(
    val version: Int = META_VERSION,
    val vaultId: String,
    val kdf: KdfConfig,
    val verifier: SealedBlob,
    var wrappedDek: SealedBlob,
    var generation: Int = 0,
    var previousWrappedDek: SealedBlob? = null,
    var previousGeneration: Int? = null,
    var recovery: SealedBlob? = null,
    val recoverySalt: String? = null,
    var recoveryKekWrapped: SealedBlob? = null,
    var duressKdf: KdfConfig? = null,
    var duressVerifier: SealedBlob? = null,
    val policy: Policy = Policy(),
    val state: LockState = LockState()
)

class FileVault(
    private val rootDir: File,
    private val crypto: CryptoApi,
    private val kdfParams: KdfParams = KdfParams.Balanced,
    private val deleteFile: (File) -> Boolean = { it.delete() }
) : Vault {

    private val metaFile = File(rootDir, "wault.vault")
    private val stagedPairing = File(rootDir, "wault.pairing.pending")
    private val dbFile = File(rootDir, "wault.db")
    private val wipeMarker = File(rootDir, "wault.wipe.pending")

    private val json = Json { prettyPrint = false; ignoreUnknownKeys = true; encodeDefaults = true }
    private val lock = Any()

    @Volatile private var dek: ByteArray? = null
    @Volatile private var previousDek: ByteArray? = null
    @Volatile private var kek: ByteArray? = null
    @Volatile private var recoveryKek: ByteArray? = null
    @Volatile private var cached: VaultMeta? = null
    private var duressRemoved = false

    init {
        if (!rootDir.exists()) rootDir.mkdirs()
    }

    override fun isInitialized(): Boolean = metaFile.exists() && metaFile.length() > 0 && !holdsOnlyZeros(metaFile)

    private fun holdsOnlyZeros(file: File): Boolean =
        runCatching { file.readBytes().all { it == 0.toByte() } }.getOrDefault(false)

    override fun isUnlocked(): Boolean = dek != null

    override fun <T> withOpenSession(block: () -> T): T? = synchronized(lock) {
        if (isUnlocked()) block() else null
    }

    override fun metaPath(): String = metaFile.absolutePath

    override fun databasePath(): String = dbFile.absolutePath

    override fun nowMillis(): Long = System.currentTimeMillis()

    override fun vaultId(): String? = readMeta()?.vaultId

    override fun keyGeneration(): Int = (cached ?: readMeta())?.generation ?: 0

    override fun isRotationPending(): Boolean = (cached ?: readMeta())?.previousWrappedDek != null

    override fun pendingRotation(): RotationHandle? {
        val meta = cached ?: readMeta() ?: return null
        if (meta.previousWrappedDek == null) return null
        return RotationHandle(checkNotNull(meta.previousGeneration), meta.generation)
    }

    override fun setup(masterPassword: String): SetupOutcome = synchronized(lock) {
        require(masterPassword.isNotEmpty()) { "master password" }
        val vaultId = crypto.randomBytes(16).toHex()
        val newDek = crypto.randomBytes(DEK_LEN)
        val recoveryBytes = crypto.randomBytes(RECOVERY_LEN)
        val recoveryKey = formatRecoveryKey(recoveryBytes)

        val salt = crypto.randomBytes(SALT_LEN)
        val derivedKek = crypto.argon2id(masterPassword.encodeToByteArray(), salt, kdfParams, KEK_LEN)
        val recoverySalt = crypto.randomBytes(SALT_LEN)
        val recoveryKek = crypto.hkdf(recoveryBytes, recoverySalt, RECOVERY_INFO, KEK_LEN)

        try {
            val meta = VaultMeta(
                vaultId = vaultId,
                kdf = KdfConfig(
                    memoryKib = kdfParams.memoryKib,
                    iterations = kdfParams.iterations,
                    parallelism = kdfParams.parallelism,
                    salt = salt.toHex()
                ),
                verifier = seal(derivedKek, VERIFIER_PLAINTEXT),
                wrappedDek = seal(derivedKek, newDek),
                generation = 0,
                recovery = seal(recoveryKek, newDek),
                recoverySalt = recoverySalt.toHex(),
                recoveryKekWrapped = seal(derivedKek, recoveryKek)
            )
            writeMeta(meta)
            cached = meta
            dek = newDek.copyOf()
            kek = derivedKek.copyOf()
            return SetupOutcome(vaultId, recoveryKey)
        } finally {
            derivedKek.zero()
            recoveryKek.zero()
            newDek.zero()
            recoveryBytes.zero()
        }
    }

    override fun adoptDataKey(dataKey: ByteArray, masterPassword: String, generation: Int): Unit = synchronized(lock) {
        check(!stagedPairing.exists())
        withAdoptedMetadata(dataKey, masterPassword, generation) { meta, derivedKek ->
            writeMeta(meta)
            installAdoptedMetadata(meta, dataKey, derivedKek)
        }
    }

    override fun adoptPairedDataKey(
        dataKey: ByteArray,
        masterPassword: String,
        generation: Int,
        commit: (ByteArray) -> Unit
    ): Unit = synchronized(lock) {
        check(!stagedPairing.exists() && !isRotationPending())
        require(dataKey.size == DEK_LEN && generation >= 0)
        val meta = checkNotNull(readMeta())
        check(isUnlocked() && meta.state.lockoutUntilMillis <= nowMillis())
        val password = masterPassword.encodeToByteArray()
        val derivedKek = try {
            crypto.argon2id(password, meta.kdf.salt.hexToBytes(), meta.kdf.params(), KEK_LEN)
        } finally {
            password.zero()
        }
        try {
            val verifier = checkNotNull(open(derivedKek, meta.verifier)) { "Vault authentication failed" }
            try {
                check(crypto.constantTimeEquals(verifier, VERIFIER_PLAINTEXT))
            } finally {
                verifier.zero()
            }
            val recovery = if (meta.recovery == null) null else checkNotNull(rewrapRecovery(meta, derivedKek, dataKey))
            val updated = meta.copy(
                wrappedDek = seal(derivedKek, dataKey),
                generation = generation,
                recovery = recovery,
                state = LockState()
            )
            val encoded = json.encodeToString(VaultMeta.serializer(), updated).encodeToByteArray()
            writeAtomic(stagedPairing, encoded)
            lock()
            commit(pairingDigest(encoded))
            promotePairing()
            installAdoptedMetadata(updated, dataKey, derivedKek)
        } finally {
            derivedKek.zero()
        }
    }

    override fun recoverPairedDataKey(committed: ByteArray?): Unit = synchronized(lock) {
        if (!stagedPairing.exists()) {
            if (committed != null) check(pairingDigest(metaFile.readBytes()).contentEquals(committed))
            return@synchronized
        }
        if (committed == null) {
            Files.delete(stagedPairing.toPath())
        } else {
            check(pairingDigest(stagedPairing.readBytes()).contentEquals(committed))
            promotePairing()
        }
        lock()
        cached = null
    }

    private fun pairingDigest(bytes: ByteArray): ByteArray = crypto.hash(
        "wault-pair-v2-local-commit".encodeToByteArray() + bytes
    )

    private fun promotePairing() {
        Files.move(stagedPairing.toPath(), metaFile.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
    }

    private inline fun withAdoptedMetadata(
        dataKey: ByteArray,
        masterPassword: String,
        generation: Int,
        block: (VaultMeta, ByteArray) -> Unit
    ) {
        require(dataKey.size == DEK_LEN && masterPassword.isNotEmpty() && generation >= 0)
        val existing = readMeta()
        val vaultId = existing?.vaultId ?: crypto.randomBytes(16).toHex()
        val salt = crypto.randomBytes(SALT_LEN)
        val password = masterPassword.encodeToByteArray()
        val derivedKek = try {
            crypto.argon2id(password, salt, kdfParams, KEK_LEN)
        } finally {
            password.zero()
        }
        try {
            val meta = VaultMeta(
                vaultId = vaultId,
                kdf = KdfConfig(
                    memoryKib = kdfParams.memoryKib,
                    iterations = kdfParams.iterations,
                    parallelism = kdfParams.parallelism,
                    salt = salt.toHex()
                ),
                verifier = seal(derivedKek, VERIFIER_PLAINTEXT),
                wrappedDek = seal(derivedKek, dataKey),
                generation = generation,
                policy = existing?.policy ?: Policy()
            )
            block(meta, derivedKek)
        } finally {
            derivedKek.zero()
        }
    }

    private fun installAdoptedMetadata(meta: VaultMeta, dataKey: ByteArray, derivedKek: ByteArray) {
        cached = meta
        previousDek?.zero()
        previousDek = null
        dek?.zero()
        dek = dataKey.copyOf()
        kek?.zero()
        kek = derivedKek.copyOf()
    }

    override fun unlock(masterPassword: String): UnlockOutcome = synchronized(lock) {
        if (stagedPairing.exists()) return UnlockOutcome.Error("Pairing recovery required")
        val meta = readMeta() ?: return UnlockOutcome.NotInitialized
        val now = nowMillis()
        if (meta.state.lockoutUntilMillis > now) return UnlockOutcome.LockedOut(meta.state.lockoutUntilMillis)

        val matchesDuress = isDuressPassword(masterPassword)

        val derivedKek = runCatching {
            crypto.argon2id(
                masterPassword.encodeToByteArray(),
                meta.kdf.salt.hexToBytes(),
                meta.kdf.params(),
                KEK_LEN
            )
        }.getOrElse {
            return if (matchesDuress) UnlockOutcome.Duress else UnlockOutcome.Error(it.message ?: "key derivation failed")
        }

        var keepKek = false
        try {
            val verified = isMasterKek(derivedKek, meta)
            if (!verified && matchesDuress) return UnlockOutcome.Duress
            if (!verified) {
                meta.state.failedAttempts += 1
                meta.state.lockoutUntilMillis = lockoutFor(meta.state.failedAttempts)
                writeMeta(meta)
                cached = meta
                return if (meta.state.lockoutUntilMillis > nowMillis()) {
                    UnlockOutcome.LockedOut(meta.state.lockoutUntilMillis)
                } else {
                    UnlockOutcome.Wrong((LOCKOUT_THRESHOLD - meta.state.failedAttempts).coerceAtLeast(0))
                }
            }

            val unwrapped = open(derivedKek, meta.wrappedDek)
                ?: return UnlockOutcome.Error("data key could not be unwrapped")

            meta.state.failedAttempts = 0
            meta.state.lockoutUntilMillis = 0L
            if (matchesDuress) {
                meta.duressKdf = null
                meta.duressVerifier = null
            }
            writeMeta(meta)
            if (matchesDuress) duressRemoved = true
            cached = meta
            dek = unwrapped
            previousDek = meta.previousWrappedDek?.let { open(derivedKek, it) }
            kek = derivedKek.copyOf()
            keepKek = true
            return UnlockOutcome.Success
        } finally {
            if (!keepKek) derivedKek.zero()
        }
    }

    override fun unlockWithRecoveryKey(recoveryKey: String): UnlockOutcome = synchronized(lock) {
        if (stagedPairing.exists()) return UnlockOutcome.Error("Pairing recovery required")
        val meta = readMeta() ?: return UnlockOutcome.NotInitialized
        val blob = meta.recovery ?: return UnlockOutcome.Error("no recovery key on this vault")
        val saltHex = meta.recoverySalt ?: return UnlockOutcome.Error("no recovery key on this vault")
        val normalized = recoveryKey.uppercase().filter { it.isLetterOrDigit() }
        val bytes = runCatching { normalized.base32ToBytes() }
            .getOrElse { return UnlockOutcome.Error("recovery key is malformed") }

        val candidate = crypto.hkdf(bytes, saltHex.hexToBytes(), RECOVERY_INFO, KEK_LEN)
        try {
            val unwrapped = open(candidate, blob) ?: return UnlockOutcome.Wrong(0)
            lock()
            dek = unwrapped
            recoveryKek = candidate.copyOf()
            meta.state.failedAttempts = 0
            meta.state.lockoutUntilMillis = 0L
            writeMeta(meta)
            cached = meta
            return UnlockOutcome.Success
        } finally {
            candidate.zero()
            bytes.zero()
        }
    }

    override fun lock() = synchronized(lock) {
        dek?.zero()
        previousDek?.zero()
        kek?.zero()
        recoveryKek?.zero()
        dek = null
        previousDek = null
        kek = null
        recoveryKek = null
    }

    override fun changeMasterPassword(current: String, new: String): Boolean = synchronized(lock) {
        require(new.isNotEmpty()) { "new master password" }
        val meta = readMeta() ?: return false
        val currentKek = crypto.argon2id(
            current.encodeToByteArray(),
            meta.kdf.salt.hexToBytes(),
            meta.kdf.params(),
            KEK_LEN
        )
        val currentDek: ByteArray
        val carriedPrevious: ByteArray?
        val carriedRecoveryKek: ByteArray?
        try {
            if (!isMasterKek(currentKek, meta)) return false
            if (isDuressPassword(new)) throw DuressPasswordConflictException()
            currentDek = open(currentKek, meta.wrappedDek) ?: return false
            carriedPrevious = meta.previousWrappedDek?.let { open(currentKek, it) }
            carriedRecoveryKek = meta.recoveryKekWrapped?.let { open(currentKek, it) }
        } finally {
            currentKek.zero()
        }

        val newSalt = crypto.randomBytes(SALT_LEN)
        val newKek = crypto.argon2id(new.encodeToByteArray(), newSalt, kdfParams, KEK_LEN)
        try {
            val updated = meta.copy(
                kdf = KdfConfig(
                    memoryKib = kdfParams.memoryKib,
                    iterations = kdfParams.iterations,
                    parallelism = kdfParams.parallelism,
                    salt = newSalt.toHex()
                ),
                verifier = seal(newKek, VERIFIER_PLAINTEXT),
                wrappedDek = seal(newKek, currentDek),
                previousWrappedDek = carriedPrevious?.let { seal(newKek, it) },
                recoveryKekWrapped = carriedRecoveryKek?.let { seal(newKek, it) },
                state = LockState()
            )
            writeMeta(updated)
            cached = updated
            dek?.zero()
            dek = currentDek.copyOf()
            previousDek?.zero()
            previousDek = carriedPrevious?.copyOf()
            kek?.zero()
            kek = newKek.copyOf()
            recoveryKek?.zero()
            recoveryKek = null
            return true
        } finally {
            newKek.zero()
            currentDek.zero()
            carriedPrevious?.zero()
            carriedRecoveryKek?.zero()
        }
    }

    override fun canResetMasterPassword(): Boolean =
        dek != null && recoveryKek != null && (cached ?: readMeta())?.previousWrappedDek == null

    override fun resetMasterPassword(new: String): Boolean = synchronized(lock) {
        require(new.isNotEmpty()) { "new master password" }
        if (!canResetMasterPassword()) return false
        val meta = readMeta() ?: return false
        val currentDek = dek ?: return false
        val currentRecoveryKek = recoveryKek ?: return false
        if (isDuressPassword(new)) throw DuressPasswordConflictException()
        val salt = crypto.randomBytes(SALT_LEN)
        val newKek = crypto.argon2id(new.encodeToByteArray(), salt, kdfParams, KEK_LEN)
        try {
            val updated = meta.copy(
                kdf = KdfConfig(
                    memoryKib = kdfParams.memoryKib,
                    iterations = kdfParams.iterations,
                    parallelism = kdfParams.parallelism,
                    salt = salt.toHex()
                ),
                verifier = seal(newKek, VERIFIER_PLAINTEXT),
                wrappedDek = seal(newKek, currentDek),
                recoveryKekWrapped = seal(newKek, currentRecoveryKek),
                state = LockState()
            )
            writeMeta(updated)
            cached = updated
            kek?.zero()
            kek = newKek.copyOf()
            currentRecoveryKek.zero()
            recoveryKek = null
            return true
        } finally {
            newKek.zero()
        }
    }

    override fun issueRecoveryKey(): String? = synchronized(lock) {
        val dataKey = dek ?: throw VaultLockedException()
        val activeKek = kek ?: return null
        val meta = checkNotNull(readMeta()) { "vault metadata could not be read" }
        val recoveryBytes = crypto.randomBytes(RECOVERY_LEN)
        val salt = crypto.randomBytes(SALT_LEN)
        val issuedKek = crypto.hkdf(recoveryBytes, salt, RECOVERY_INFO, KEK_LEN)
        try {
            val updated = meta.copy(
                recovery = seal(issuedKek, dataKey),
                recoverySalt = salt.toHex(),
                recoveryKekWrapped = seal(activeKek, issuedKek)
            )
            writeMeta(updated)
            cached = updated
            return formatRecoveryKey(recoveryBytes)
        } finally {
            issuedKek.zero()
            recoveryBytes.zero()
        }
    }

    override fun <T> withDataKey(block: (ByteArray) -> T): T {
        val key = dek ?: throw VaultLockedException()
        return block(key)
    }

    override fun <T> withDataKeyFor(generation: Int, block: (ByteArray) -> T): T? {
        val meta = cached ?: readMeta() ?: return null
        val current = dek ?: throw VaultLockedException()
        if (generation == meta.generation) return block(current)
        if (generation == meta.previousGeneration) {
            val older = previousDek ?: return null
            return block(older)
        }
        return null
    }

    override fun beginRotation(): RotationHandle? = synchronized(lock) {
        val meta = readMeta() ?: return null
        val currentDek = dek ?: throw VaultLockedException()
        val activeKek = kek ?: return null
        if (meta.previousWrappedDek != null) {
            return pendingRotation()
        }

        if (meta.generation == Int.MAX_VALUE) return null
        val newDek = crypto.randomBytes(DEK_LEN)
        try {
            val recovery = rewrapRecovery(meta, activeKek, newDek)
            if (meta.recovery != null && recovery == null) return null
            val updated = meta.copy(
                wrappedDek = seal(activeKek, newDek),
                generation = meta.generation + 1,
                previousWrappedDek = seal(activeKek, currentDek),
                previousGeneration = meta.generation,
                recovery = recovery
            )
            writeMeta(updated)
            cached = updated
            previousDek?.zero()
            previousDek = currentDek.copyOf()
            dek = newDek.copyOf()
            return RotationHandle(meta.generation, updated.generation)
        } finally {
            newDek.zero()
        }
    }

    private fun rewrapRecovery(meta: VaultMeta, activeKek: ByteArray, newDek: ByteArray): SealedBlob? {
        if (meta.recovery == null) return null
        val wrapped = meta.recoveryKekWrapped ?: return null
        val recoveryKek = open(activeKek, wrapped) ?: return null
        try {
            return seal(recoveryKek, newDek)
        } finally {
            recoveryKek.zero()
        }
    }

    override fun adoptRotatedKey(newDataKey: ByteArray, generation: Int): RotationHandle? = synchronized(lock) {
        require(newDataKey.size == DEK_LEN) { "data key size" }
        val meta = readMeta() ?: return null
        val currentDek = dek ?: throw VaultLockedException()
        val activeKek = kek ?: return null
        if (generation <= meta.generation || meta.previousWrappedDek != null) return null
        val recovery = rewrapRecovery(meta, activeKek, newDataKey)
        if (meta.recovery != null && recovery == null) return null

        val updated = meta.copy(
            wrappedDek = seal(activeKek, newDataKey),
            generation = generation,
            previousWrappedDek = seal(activeKek, currentDek),
            previousGeneration = meta.generation,
            recovery = recovery
        )
        writeMeta(updated)
        cached = updated
        previousDek?.zero()
        previousDek = currentDek.copyOf()
        dek = newDataKey.copyOf()
        return RotationHandle(meta.generation, generation)
    }

    override fun completeRotation(): Unit = synchronized(lock) {
        val meta = readMeta() ?: return
        if (meta.previousWrappedDek == null) return
        val updated = meta.copy(previousWrappedDek = null, previousGeneration = null)
        writeMeta(updated)
        cached = updated
        previousDek?.zero()
        previousDek = null
    }

    override fun hasDuressPassword(): Boolean = (cached ?: readMeta())?.duressVerifier != null

    override fun setDuressPassword(password: String): Unit = synchronized(lock) {
        require(password.isNotEmpty()) { "duress password" }
        val meta = readMeta() ?: return
        if (opensAsMaster(password, meta)) throw DuressPasswordConflictException()
        val salt = crypto.randomBytes(SALT_LEN)
        val duressKek = crypto.argon2id(password.encodeToByteArray(), salt, kdfParams, KEK_LEN)
        try {
            meta.duressKdf = KdfConfig(
                memoryKib = kdfParams.memoryKib,
                iterations = kdfParams.iterations,
                parallelism = kdfParams.parallelism,
                salt = salt.toHex()
            )
            meta.duressVerifier = seal(duressKek, DURESS_PLAINTEXT)
            writeMeta(meta)
            cached = meta
        } finally {
            duressKek.zero()
        }
    }

    override fun isDuressPassword(candidate: String): Boolean {
        val meta = cached ?: readMeta() ?: return false
        val config = meta.duressKdf ?: return false
        val verifier = meta.duressVerifier ?: return false
        val duressKek = runCatching {
            crypto.argon2id(candidate.encodeToByteArray(), config.salt.hexToBytes(), config.params(), KEK_LEN)
        }.getOrElse { return false }
        try {
            return open(duressKek, verifier)?.let { crypto.constantTimeEquals(it, DURESS_PLAINTEXT) } ?: false
        } finally {
            duressKek.zero()
        }
    }

    private fun isMasterKek(candidate: ByteArray, meta: VaultMeta): Boolean {
        val opened = open(candidate, meta.verifier) ?: return false
        try {
            return crypto.constantTimeEquals(opened, VERIFIER_PLAINTEXT)
        } finally {
            opened.zero()
        }
    }

    private fun opensAsMaster(password: String, meta: VaultMeta): Boolean {
        val candidate = crypto.argon2id(password.encodeToByteArray(), meta.kdf.salt.hexToBytes(), meta.kdf.params(), KEK_LEN)
        try {
            return isMasterKek(candidate, meta)
        } finally {
            candidate.zero()
        }
    }

    override fun takeDuressRemovalNotice(): Boolean = synchronized(lock) {
        duressRemoved.also { duressRemoved = false }
    }

    override fun clearDuressPassword(): Unit = synchronized(lock) {
        val meta = readMeta() ?: return
        meta.duressKdf = null
        meta.duressVerifier = null
        writeMeta(meta)
        cached = meta
    }

    override fun destroyKeyMaterial(): KeyMaterialDestruction = synchronized(lock) {
        lock()
        cached = null
        val primaries = listOf(metaFile, stagedPairing).filter { it.exists() }
        if (keyMaterialRemains()) {
            runCatching { wipeMarker.createNewFile() }
            syncDirectory()
        }
        val unreadable = (primaries + keyCopies()).distinct().map { overwrite(it) }
        val copies = (primaries.map { moveAside(it) } + keyCopies()).distinct()
        copies.forEach { runCatching { if (it.exists()) deleteFile(it) } }
        syncDirectory()
        val primaryGone = !metaFile.exists() && !stagedPairing.exists()
        val leftoversUnreadable = keyCopies().all { holdsOnlyZeros(it) }
        KeyMaterialDestruction(
            inaccessible = primaryGone && unreadable.all { it } && leftoversUnreadable,
            removed = !keyMaterialRemains()
        )
    }

    override fun wipe(): Boolean = synchronized(lock) {
        val key = destroyKeyMaterial()
        databaseFiles().filter { it.exists() }.forEach { runCatching { secureDelete(it) } }
        syncDirectory()
        (key.removed && !databaseFilesRemain()).also { if (it) forgetInterruptedWipe() }
    }

    override fun wipeWasInterrupted(): Boolean = !isInitialized() && (wipeMarker.exists() || keyCopies().isNotEmpty())

    override fun forgetInterruptedWipe() {
        wipeMarker.delete()
    }

    override fun keepDatabaseCopy(): Boolean = synchronized(lock) {
        val copy = File(rootDir, KEPT_DATABASE_PREFIX + nowMillis() + "-" + crypto.randomBytes(4).toHex() + ".db")
        runCatching {
            for (suffix in listOf("", "-wal")) {
                val source = File(dbFile.path + suffix)
                if (source.exists()) Files.copy(source.toPath(), File(copy.path + suffix).toPath())
            }
            syncDirectory()
            copy.length() == dbFile.length()
        }.getOrDefault(false)
    }

    private fun moveAside(file: File): File {
        val aside = File(rootDir, KEY_COPY_PREFIX + "wipe-" + crypto.randomBytes(8).toHex() + KEY_COPY_SUFFIX)
        return runCatching {
            Files.move(file.toPath(), aside.toPath(), StandardCopyOption.ATOMIC_MOVE)
            aside
        }.getOrDefault(file)
    }

    private fun overwrite(file: File): Boolean {
        if (!file.exists()) return true
        runCatching {
            RandomAccessFile(file, "rw").use { raf ->
                val zeros = ByteArray(minOf(raf.length(), SINGLE_WRITE_LIMIT).toInt())
                var remaining = raf.length()
                raf.seek(0)
                while (remaining > 0) {
                    val n = minOf(remaining, zeros.size.toLong()).toInt()
                    raf.write(zeros, 0, n)
                    remaining -= n
                }
                raf.fd.sync()
            }
        }
        return runCatching { file.readBytes().all { it == 0.toByte() } }.getOrDefault(false)
    }

    private fun syncDirectory() {
        runCatching {
            if (java.nio.file.Files.getFileAttributeView(rootDir.toPath(), java.nio.file.attribute.PosixFileAttributeView::class.java) != null) {
                java.nio.channels.FileChannel.open(rootDir.toPath(), java.nio.file.StandardOpenOption.READ).use { it.force(true) }
            }
        }
    }

    override fun keyMaterialRemains(): Boolean =
        metaFile.exists() || stagedPairing.exists() || keyCopies().isNotEmpty()

    override fun databaseFilesRemain(): Boolean = databaseFiles().any { it.exists() }

    private fun keyCopies(): List<File> =
        rootDir.listFiles { file -> file.name.startsWith(KEY_COPY_PREFIX) && file.name.endsWith(KEY_COPY_SUFFIX) }?.toList().orEmpty()

    private fun databaseFiles(): List<File> =
        listOf(dbFile, File(rootDir, "wault.db-wal"), File(rootDir, "wault.db-shm"), File(rootDir, "wault.db-journal")) +
            rootDir.listFiles { file -> file.name.startsWith(KEPT_DATABASE_PREFIX) }.orEmpty()

    override fun autoLockSeconds(): Int = (cached ?: readMeta())?.policy?.autoLockSeconds ?: AutoLock.IMMEDIATE

    override fun setAutoLockSeconds(value: Int) = mutatePolicy { it.autoLockSeconds = value }

    override fun isClipboardClearEnabled(): Boolean = (cached ?: readMeta())?.policy?.clipboardClear ?: true

    override fun setClipboardClearEnabled(enabled: Boolean) = mutatePolicy { it.clipboardClear = enabled }

    override fun isScreenshotBlockingEnabled(): Boolean = (cached ?: readMeta())?.policy?.screenshotBlocking ?: true

    override fun setScreenshotBlockingEnabled(enabled: Boolean) = mutatePolicy { it.screenshotBlocking = enabled }

    override fun failedAttempts(): Int = (cached ?: readMeta())?.state?.failedAttempts ?: 0

    override fun lockoutUntilMillis(): Long = (cached ?: readMeta())?.state?.lockoutUntilMillis ?: 0L

    private fun mutatePolicy(change: (Policy) -> Unit): Unit = synchronized(lock) {
        val meta = readMeta() ?: return
        change(meta.policy)
        writeMeta(meta)
        cached = meta
    }

    private fun seal(key: ByteArray, plaintext: ByteArray): SealedBlob {
        val nonce = crypto.randomBytes(NONCE_LEN)
        return SealedBlob(nonce.toHex(), crypto.aeadSeal(key, nonce, plaintext).toHex())
    }

    private fun open(key: ByteArray, blob: SealedBlob): ByteArray? = runCatching {
        crypto.aeadOpen(key, blob.nonce.hexToBytes(), blob.ciphertext.hexToBytes())
    }.getOrNull()

    private fun lockoutFor(attempts: Int): Long {
        val delaySeconds = when {
            attempts < 3 -> 0L
            attempts == 3 -> 5L
            attempts == 4 -> 15L
            attempts == 5 -> 30L
            attempts == 6 -> 60L
            attempts == 7 -> 5L * 60L
            attempts == 8 -> 15L * 60L
            attempts == 9 -> 60L * 60L
            else -> 24L * 60L * 60L
        }
        return if (delaySeconds <= 0L) 0L else nowMillis() + delaySeconds * 1000L
    }

    private fun readMeta(): VaultMeta? {
        if (!metaFile.exists()) return null
        return runCatching {
            json.decodeFromString(VaultMeta.serializer(), metaFile.readText())
        }.getOrNull()
    }

    private fun writeMeta(meta: VaultMeta) =
        writeAtomic(metaFile, json.encodeToString(VaultMeta.serializer(), meta).encodeToByteArray())

    private fun writeAtomic(destination: File, bytes: ByteArray) {
        val temp = Files.createTempFile(rootDir.toPath(), KEY_COPY_PREFIX, KEY_COPY_SUFFIX)
        try {
            RandomAccessFile(temp.toFile(), "rw").use { handle ->
                handle.write(bytes)
                handle.fd.sync()
            }
            Files.move(temp, destination.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally {
            Files.deleteIfExists(temp)
        }
    }

    private fun formatRecoveryKey(bytes: ByteArray): String =
        bytes.toBase32().chunked(4).joinToString("-")

    private fun secureDelete(file: File) {
        if (!file.exists()) return
        runCatching {
            if (file.length() > 0) {
                RandomAccessFile(file, "rw").use { raf ->
                    val zeros = ByteArray(4096)
                    var remaining = raf.length()
                    raf.seek(0)
                    while (remaining > 0) {
                        val n = minOf(remaining, zeros.size.toLong()).toInt()
                        raf.write(zeros, 0, n)
                        remaining -= n
                    }
                    raf.fd.sync()
                }
            }
        }
        deleteFile(file)
    }
}
