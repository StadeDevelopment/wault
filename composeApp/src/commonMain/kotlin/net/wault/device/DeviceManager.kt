package net.wault.device

import net.wault.crypto.CryptoApi
import net.wault.crypto.zero
import net.wault.crypto.KeyPair
import net.wault.crypto.toHex
import net.wault.db.WaultDb
import net.wault.security.SecretBox
import net.wault.sync.PairedDevice
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

private const val KV_DEVICE_ID = "device.id"
private const val KV_DEVICE_LABEL = "device.label"
private const val KV_SIGNING_KEYS = "device.signingKeys"
private const val KV_AGREEMENT_KEYS = "device.agreementKeys"

data class LocalDevice(
    val id: String,
    val label: String,
    val platform: String,
    val signing: KeyPair,
    val agreement: KeyPair
)

internal const val PAIRING_COMMIT = "pairing.v2.commit"

data class PeerDevice(
    val id: String,
    val label: String,
    val platform: String,
    val signingKey: ByteArray,
    val agreementKey: ByteArray,
    val rootKey: ByteArray,
    val isInitiator: Boolean,
    val onionAddress: String?,
    val lanAddress: String?,
    val keyGeneration: Int,
    val pqRequired: Boolean = false
) {
    override fun equals(other: Any?): Boolean = other is PeerDevice && id == other.id
    override fun hashCode(): Int = id.hashCode()
}

class DeviceManager(
    private val db: WaultDb,
    private val crypto: CryptoApi,
    private val secretBox: SecretBox,
    private val platformName: String,
    private val defaultLabel: String,
    private val clock: () -> Long
) {
    private val _paired = MutableStateFlow<List<PairedDevice>>(emptyList())
    val paired: StateFlow<List<PairedDevice>> = _paired.asStateFlow()

    private var cachedLocal: LocalDevice? = null

    fun localDevice(): LocalDevice {
        cachedLocal?.let { return it }

        val existingId = readKv(KV_DEVICE_ID)?.decodeToString()
        val device = if (existingId == null) {
            provisionLocalDevice()
        } else {
            LocalDevice(
                id = existingId,
                label = readKv(KV_DEVICE_LABEL)?.decodeToString() ?: defaultLabel,
                platform = platformName,
                signing = readKeyPair(KV_SIGNING_KEYS) ?: crypto.generateSigningKeyPair(),
                agreement = readKeyPair(KV_AGREEMENT_KEYS) ?: crypto.generateAgreementKeyPair()
            )
        }
        cachedLocal = device
        return device
    }

    fun exportLocalIdentity(): LocalDevice = localDevice()

    fun restoreLocalIdentity(device: LocalDevice) {
        writeKv(KV_DEVICE_ID, device.id.encodeToByteArray())
        writeKv(KV_DEVICE_LABEL, device.label.encodeToByteArray())
        writeKeyPair(KV_SIGNING_KEYS, device.signing)
        writeKeyPair(KV_AGREEMENT_KEYS, device.agreement)
        cachedLocal = device
    }

    fun hasLocalIdentity(): Boolean = readKv(KV_DEVICE_ID) != null

    fun rename(label: String) {
        writeKv(KV_DEVICE_LABEL, label.encodeToByteArray())
        cachedLocal = cachedLocal?.copy(label = label)
    }

    fun load() {
        _paired.value = db.waultDbQueries.selectAllDevices().executeAsList().map { row ->
            PairedDevice(
                id = row.id,
                label = row.label,
                platform = row.platform,
                onionAddress = row.onionAddress,
                pairedAt = row.pairedAt,
                lastSyncedAt = row.lastSyncedAt,
                revoked = row.revoked != 0L,
                keyGeneration = row.keyGeneration.toInt()
            )
        }
    }

    fun remember(
        id: String,
        label: String,
        platform: String,
        signingKey: ByteArray,
        agreementKey: ByteArray,
        rootKey: ByteArray,
        isInitiator: Boolean,
        onionAddress: String?,
        lanAddress: String?,
        keyGeneration: Int
    ) {
        db.waultDbQueries.upsertDevice(
            id,
            label,
            platform,
            signingKey,
            agreementKey,
            secretBox.seal(SecretBox.DEVICE_ROOT, id, rootKey),
            if (isInitiator) 1L else 0L,
            onionAddress,
            lanAddress,
            clock(),
            0L,
            0L,
            keyGeneration.toLong()
        )
        load()
    }

    internal fun canAdoptPairedVault(): Boolean {
        val queries = db.waultDbQueries
        return queries.selectAllItemsIncludingDeleted().executeAsList().isEmpty() &&
            queries.selectAllFolders().executeAsList().isEmpty() &&
            queries.selectAllDevices().executeAsList().isEmpty()
    }

    internal fun hasPairingRecord(id: String): Boolean =
        db.waultDbQueries.selectDevice(id).executeAsOneOrNull() != null

    internal fun matchesPairingRecord(offer: net.wault.sync.PairingOffer): Boolean {
        val row = db.waultDbQueries.selectDevice(offer.deviceId).executeAsOneOrNull() ?: return false
        return row.revoked == 0L && belongsTo(row, offer)
    }

    internal fun matchesRevokedRecord(offer: net.wault.sync.PairingOffer): Boolean {
        val row = db.waultDbQueries.selectDevice(offer.deviceId).executeAsOneOrNull() ?: return false
        return row.revoked != 0L && belongsTo(row, offer)
    }

    private fun belongsTo(row: net.wault.db.Device, offer: net.wault.sync.PairingOffer): Boolean =
        row.signingKey.contentEquals(offer.signingKey) && row.agreementKey.contentEquals(offer.agreementKey)

    internal fun rememberHybrid(
        offer: net.wault.sync.PairingOffer,
        rootKey: ByteArray,
        ratchetKem: ByteArray,
        snapshot: ByteArray,
        isInitiator: Boolean,
        generation: Int
    ) {
        require(rootKey.size == 32 && ratchetKem.size == 1184)
        val id = offer.deviceId
        val queries = db.waultDbQueries
        queries.transaction {
            val existing = queries.selectDevice(id).executeAsOneOrNull()
            check(existing == null || belongsTo(existing, offer))
            val record = byteArrayOf(2) + rootKey + ratchetKem
            val sealedRoot = try {
                secretBox.seal(SecretBox.DEVICE_ROOT, id, record)
            } finally {
                record.zero()
            }
            queries.upsertDevice(
                id, existing?.label ?: offer.label, existing?.platform ?: offer.platform,
                offer.signingKey, offer.agreementKey, sealedRoot, if (isInitiator) 1L else 0L,
                offer.onionAddress ?: existing?.onionAddress, offer.lanHint ?: existing?.lanAddress,
                existing?.pairedAt ?: clock(), existing?.lastSyncedAt ?: 0L, 0L, generation.toLong()
            )
            queries.upsertRatchetSession(id, secretBox.seal(SecretBox.RATCHET_STATE, id, snapshot), clock())
        }
        load()
    }

    internal fun commitJoinedPeer(
        local: LocalDevice,
        offer: net.wault.sync.PairingOffer,
        root: ByteArray,
        peerKem: ByteArray,
        snapshot: ByteArray,
        dataKey: ByteArray,
        generation: Int,
        marker: ByteArray
    ) {
        require(root.size == 32 && peerKem.size == 1184 && marker.size == 32)
        val id = offer.deviceId
        val queries = db.waultDbQueries
        queries.transaction {
            check(canAdoptPairedVault())
            val rootRecord = byteArrayOf(2) + root + peerKem
            val sealedRoot = try {
                secretBox.sealWith(dataKey, generation, SecretBox.DEVICE_ROOT, id, rootRecord)
            } finally {
                rootRecord.zero()
            }
            queries.upsertDevice(
                id, offer.label, offer.platform, offer.signingKey, offer.agreementKey, sealedRoot,
                0L, offer.onionAddress, offer.lanHint, clock(), 0L, 0L, generation.toLong()
            )
            queries.upsertRatchetSession(id, secretBox.sealWith(dataKey, generation, SecretBox.RATCHET_STATE, id, snapshot), clock())
            writeKv(KV_DEVICE_ID, local.id.encodeToByteArray())
            writeKv(KV_DEVICE_LABEL, local.label.encodeToByteArray())
            writeKeyPair(KV_SIGNING_KEYS, local.signing) { name, payload ->
                secretBox.sealWith(dataKey, generation, SecretBox.DEVICE_KEYS, name, payload)
            }
            writeKeyPair(KV_AGREEMENT_KEYS, local.agreement) { name, payload ->
                secretBox.sealWith(dataKey, generation, SecretBox.DEVICE_KEYS, name, payload)
            }
            writeKv(PAIRING_COMMIT, marker)
        }
    }

    internal fun finishJoinedPeer() {
        db.waultDbQueries.deleteKv(PAIRING_COMMIT)
        load()
    }

    fun peer(deviceId: String): PeerDevice? {
        val row = db.waultDbQueries.selectDevice(deviceId).executeAsOneOrNull() ?: return null
        if (row.revoked != 0L) return null
        val record = secretBox.open(SecretBox.DEVICE_ROOT, row.id, row.sealedRootKey) ?: return null
        val pqRequired = record.size == 1217 && record[0] == 2.toByte()
        val rootKey = when {
            pqRequired -> record.copyOfRange(1, 33)
            record.size == 32 -> record
            else -> return null
        }
        return PeerDevice(
            id = row.id,
            label = row.label,
            platform = row.platform,
            signingKey = row.signingKey,
            agreementKey = row.agreementKey,
            rootKey = rootKey,
            isInitiator = row.isInitiator != 0L,
            onionAddress = row.onionAddress,
            lanAddress = row.lanAddress,
            keyGeneration = row.keyGeneration.toInt(),
            pqRequired = pqRequired
        )
    }

    fun peers(): List<PeerDevice> =
        db.waultDbQueries.selectDevices().executeAsList().mapNotNull { peer(it.id) }

    fun markKeyGeneration(deviceId: String, generation: Int) {
        db.waultDbQueries.markDeviceKeyGeneration(generation.toLong(), deviceId)
        load()
    }

    fun updateAddresses(deviceId: String, onionAddress: String?, lanAddress: String?) {
        db.waultDbQueries.updateDeviceAddresses(onionAddress, lanAddress, deviceId)
        load()
    }

    fun revoke(deviceId: String) {
        db.waultDbQueries.transaction {
            db.waultDbQueries.revokeDevice(deviceId)
            db.waultDbQueries.deleteRatchetSession(deviceId)
            db.waultDbQueries.upsertSyncCursor(deviceId, 0L, 0L)
        }
        load()
    }

    fun activePeers(): List<PairedDevice> = _paired.value.filterNot { it.revoked }

    private fun provisionLocalDevice(): LocalDevice {
        val device = LocalDevice(
            id = crypto.randomBytes(16).toHex(),
            label = defaultLabel,
            platform = platformName,
            signing = crypto.generateSigningKeyPair(),
            agreement = crypto.generateAgreementKeyPair()
        )
        writeKv(KV_DEVICE_ID, device.id.encodeToByteArray())
        writeKv(KV_DEVICE_LABEL, device.label.encodeToByteArray())
        writeKeyPair(KV_SIGNING_KEYS, device.signing)
        writeKeyPair(KV_AGREEMENT_KEYS, device.agreement)
        return device
    }

    private fun readKv(key: String): ByteArray? =
        db.waultDbQueries.getKv(key).executeAsOneOrNull()

    private fun writeKv(key: String, value: ByteArray) {
        db.waultDbQueries.putKv(key, value)
    }

    private fun readKeyPair(key: String): KeyPair? {
        val sealed = readKv(key) ?: return null
        val plaintext = secretBox.open(SecretBox.DEVICE_KEYS, key, sealed) ?: return null
        if (plaintext.isEmpty()) return null
        val split = plaintext[0].toInt() and 0xFF
        if (plaintext.size < 1 + split) return null
        return KeyPair(
            publicKey = plaintext.copyOfRange(1, 1 + split),
            privateKey = plaintext.copyOfRange(1 + split, plaintext.size)
        )
    }

    private fun writeKeyPair(
        key: String,
        keyPair: KeyPair,
        seal: (String, ByteArray) -> ByteArray = { name, payload ->
            secretBox.seal(SecretBox.DEVICE_KEYS, name, payload)
        }
    ) {
        require(keyPair.publicKey.size < 256) { "public key too large to frame" }
        val payload = byteArrayOf(keyPair.publicKey.size.toByte()) + keyPair.publicKey + keyPair.privateKey
        try {
            writeKv(key, seal(key, payload))
        } finally {
            payload.zero()
        }
    }
}
