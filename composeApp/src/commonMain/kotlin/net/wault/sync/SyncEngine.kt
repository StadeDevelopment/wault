package net.wault.sync

import net.wault.crypto.CryptoApi
import net.wault.crypto.toHex
import net.wault.db.Folder
import net.wault.db.Item
import net.wault.db.WaultDb
import net.wault.folder.FolderManager
import net.wault.item.ItemManager
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.json.Json

data class SyncStatus(
    val syncing: Boolean = false,
    val lastSyncedAt: Long = 0L,
    val lastError: String? = null,
    val pendingDeltas: Int = 0
)

private const val CURSOR_FORMAT_KEY = "sync.cursorFormat"
private const val CURSOR_FORMAT = "1"

class PreparedPush(val message: SyncMessage.Push, val since: Long)

class SyncEngine(
    private val db: WaultDb,
    private val crypto: CryptoApi,
    private val items: ItemManager,
    private val folders: FolderManager,
    private val clock: () -> Long
) {
    private val json = Json { ignoreUnknownKeys = true; classDiscriminator = "kind" }

    private val _status = MutableStateFlow(SyncStatus())
    val status: StateFlow<SyncStatus> = _status.asStateFlow()

    fun localDeltasSince(sinceUpdatedAt: Long): List<RecordDelta> =
        (db.waultDbQueries.selectItemsChangedSince(sinceUpdatedAt).executeAsList().map(Item::toDelta) +
            db.waultDbQueries.selectFoldersChangedSince(sinceUpdatedAt).executeAsList().map(Folder::toDelta))
            .sortedBy { it.updatedAt }

    fun localSnapshot(): Map<String, RecordDelta> =
        (db.waultDbQueries.selectAllItemsIncludingDeleted().executeAsList().map(Item::toDelta) +
            db.waultDbQueries.selectAllFoldersIncludingDeleted().executeAsList().map(Folder::toDelta))
            .associateBy(MergeEngine::key)

    fun applyIncoming(deltas: List<RecordDelta>, fromPeer: String): MergeOutcome {
        val outcome = db.waultDbQueries.transactionWithResult {
            val local = localSnapshot()
            val readable = deltas.filter { MergeEngine.key(it) !in local || canOpen(it) }
            MergeEngine.merge(local, readable).also { merged ->
                merged.applied.forEach { store(it) }
                merged.applied.minOfOrNull { it.updatedAt }?.let { db.waultDbQueries.reopenSyncCursors(it, fromPeer) }
            }
        }
        if (outcome.applied.any { it.kind == RecordKind.Folder }) folders.load()
        if (outcome.applied.any { it.kind == RecordKind.Item }) items.load()
        return outcome
    }

    private fun canOpen(delta: RecordDelta): Boolean = when (delta.kind) {
        RecordKind.Item -> items.canOpen(delta.id, delta.revision, delta.payload)
        RecordKind.Folder -> folders.canOpen(delta.id, delta.revision, delta.payload)
    }

    private fun store(delta: RecordDelta) {
        val deleted = if (delta.deleted) 1L else 0L
        when (delta.kind) {
            RecordKind.Item -> db.waultDbQueries.upsertItem(
                delta.id, delta.payload, delta.revision, delta.createdAt, delta.updatedAt, delta.updatedBy, deleted
            )
            RecordKind.Folder -> db.waultDbQueries.upsertFolder(
                delta.id, delta.payload, delta.revision, delta.createdAt, delta.updatedAt, delta.updatedBy, deleted
            )
        }
    }

    fun preparePush(peerDeviceId: String, generation: Int): PreparedPush = db.waultDbQueries.transactionWithResult {
        reopenEarlierCursors()
        val since = pushedCursor(peerDeviceId)
        val deltas = localDeltasSince(since)
        PreparedPush(
            message = SyncMessage.Push(
                envelopeId = newEnvelopeId(),
                deltas = deltas,
                highWaterMark = deltas.maxOfOrNull { it.updatedAt } ?: since,
                sentAt = clock(),
                generation = generation
            ),
            since = since
        )
    }

    fun completePush(peerDeviceId: String, push: PreparedPush, received: List<RecordDelta>) {
        db.waultDbQueries.transaction {
            val cursor = pushedCursor(peerDeviceId)
            val known = (push.message.deltas + received).mapTo(HashSet(), ::versionOf)
            val missed = localDeltasSince(push.since)
                .filter { it.updatedAt <= push.message.highWaterMark && versionOf(it) !in known }
                .minOfOrNull { it.updatedAt }
            val reached = if (missed == null) push.message.highWaterMark else missed - 1
            movePushedCursor(peerDeviceId, if (cursor < push.since) minOf(cursor, reached) else reached)
            db.waultDbQueries.markDeviceSynced(clock(), peerDeviceId)
        }
        _status.value = _status.value.copy(lastSyncedAt = clock(), lastError = null)
    }

    private fun versionOf(delta: RecordDelta) =
        listOf(MergeEngine.key(delta), delta.revision, delta.updatedAt, delta.updatedBy, delta.deleted)

    private fun pushedCursor(peerDeviceId: String): Long =
        db.waultDbQueries.selectSyncCursor(peerDeviceId).executeAsOneOrNull()?.lastPushedRevision ?: 0L

    private fun movePushedCursor(peerDeviceId: String, pushedUpTo: Long) {
        val pulled = db.waultDbQueries.selectSyncCursor(peerDeviceId).executeAsOneOrNull()?.lastPulledRevision ?: 0L
        db.waultDbQueries.upsertSyncCursor(peerDeviceId, pulled, pushedUpTo)
    }

    private fun reopenEarlierCursors() {
        if (db.waultDbQueries.getKv(CURSOR_FORMAT_KEY).executeAsOneOrNull()?.decodeToString() == CURSOR_FORMAT) return
        db.waultDbQueries.resetPushedCursors()
        db.waultDbQueries.putKv(CURSOR_FORMAT_KEY, CURSOR_FORMAT.encodeToByteArray())
    }

    fun recordPulled(peerDeviceId: String, pulledUpTo: Long) {
        db.waultDbQueries.transaction {
            db.waultDbQueries.upsertSyncCursor(peerDeviceId, pulledUpTo, pushedCursor(peerDeviceId))
        }
    }

    fun isDuplicate(envelopeId: String): Boolean =
        db.waultDbQueries.isEnvelopeProcessed(envelopeId).executeAsOne() > 0L

    fun markProcessed(envelopeId: String, peerDeviceId: String) {
        db.waultDbQueries.markEnvelopeProcessed(envelopeId, peerDeviceId, clock())
    }

    fun encode(message: SyncMessage): ByteArray =
        json.encodeToString(SyncMessage.serializer(), message).encodeToByteArray()

    fun decode(frame: ByteArray): SyncMessage =
        json.decodeFromString(SyncMessage.serializer(), frame.decodeToString())

    fun reportError(message: String) {
        _status.value = _status.value.copy(syncing = false, lastError = message)
    }

    fun newEnvelopeId(): String = crypto.randomBytes(16).toHex()
}

private fun Item.toDelta() = RecordDelta(
    kind = RecordKind.Item,
    id = id,
    payload = payload,
    revision = revision,
    createdAt = createdAt,
    updatedAt = updatedAt,
    updatedBy = updatedBy,
    deleted = deleted != 0L
)

private fun Folder.toDelta() = RecordDelta(
    kind = RecordKind.Folder,
    id = id,
    payload = payload,
    revision = revision,
    createdAt = createdAt,
    updatedAt = updatedAt,
    updatedBy = updatedBy,
    deleted = deleted != 0L
)
