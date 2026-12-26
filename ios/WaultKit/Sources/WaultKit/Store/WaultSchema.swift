extension WaultDatabase {
    static let schema = """
    CREATE TABLE Item (
        id TEXT NOT NULL PRIMARY KEY,
        payload BLOB NOT NULL,
        revision INTEGER NOT NULL,
        createdAt INTEGER NOT NULL,
        updatedAt INTEGER NOT NULL,
        updatedBy TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0
    );

    CREATE INDEX idxItemUpdated ON Item(updatedAt);

    CREATE TABLE Folder (
        id TEXT NOT NULL PRIMARY KEY,
        payload BLOB NOT NULL,
        revision INTEGER NOT NULL,
        createdAt INTEGER NOT NULL,
        updatedAt INTEGER NOT NULL,
        updatedBy TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE Device (
        id TEXT NOT NULL PRIMARY KEY,
        label TEXT NOT NULL,
        platform TEXT NOT NULL,
        signingKey BLOB NOT NULL,
        agreementKey BLOB NOT NULL,
        sealedRootKey BLOB NOT NULL,
        isInitiator INTEGER NOT NULL DEFAULT 0,
        onionAddress TEXT,
        lanAddress TEXT,
        pairedAt INTEGER NOT NULL,
        lastSyncedAt INTEGER NOT NULL DEFAULT 0,
        revoked INTEGER NOT NULL DEFAULT 0,
        keyGeneration INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE RatchetSession (
        deviceId TEXT NOT NULL PRIMARY KEY,
        state BLOB NOT NULL,
        updatedAt INTEGER NOT NULL
    );

    CREATE TABLE Outbox (
        id TEXT NOT NULL PRIMARY KEY,
        deviceId TEXT NOT NULL,
        envelope BLOB NOT NULL,
        queuedAt INTEGER NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0
    );

    CREATE INDEX idxOutboxDevice ON Outbox(deviceId, queuedAt);

    CREATE TABLE ProcessedEnvelope (
        envelopeId TEXT NOT NULL PRIMARY KEY,
        deviceId TEXT NOT NULL,
        processedAt INTEGER NOT NULL
    );

    CREATE INDEX idxProcessedEnvelope ON ProcessedEnvelope(processedAt);

    CREATE TABLE SyncCursor (
        deviceId TEXT NOT NULL PRIMARY KEY,
        lastPulledRevision INTEGER NOT NULL DEFAULT 0,
        lastPushedRevision INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE KeyValue (
        key TEXT NOT NULL PRIMARY KEY,
        value BLOB NOT NULL
    );

    CREATE TABLE TransportConfig (
        name TEXT NOT NULL PRIMARY KEY,
        enabled INTEGER NOT NULL DEFAULT 1,
        settings BLOB
    );

    """
}
