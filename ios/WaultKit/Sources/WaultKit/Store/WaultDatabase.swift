import Foundation
import StadeStorage

struct RecordRow: Equatable {
    var id: String
    var payload: Data
    var revision: Int64
    var createdAt: Int64
    var updatedAt: Int64
    var updatedBy: String
    var deleted: Bool

    var sealed: SealedRecord { SealedRecord(id: id, revision: revision, payload: payload) }
}

struct DeviceRow: Equatable {
    var id: String
    var label: String
    var platform: String
    var signingKey: Data
    var agreementKey: Data
    var sealedRootKey: Data
    var isInitiator: Bool
    var onionAddress: String?
    var lanAddress: String?
    var pairedAt: Int64
    var lastSyncedAt: Int64
    var revoked: Bool
    var keyGeneration: Int
}

struct SyncCursor: Equatable {
    var pulled: Int64
    var pushed: Int64
}

enum TransportKind: String {
    case lan = "LAN"
}

final class WaultDatabase {
    enum RecordTable: String {
        case item = "Item"
        case folder = "Folder"
    }

    private static let recordColumns = "id, payload, revision, createdAt, updatedAt, updatedBy, deleted"
    private static let deviceColumns = "id, label, platform, signingKey, agreementKey, sealedRootKey, isInitiator, "
        + "onionAddress, lanAddress, pairedAt, lastSyncedAt, revoked, keyGeneration"
    private static let tables = [
        "Item", "Folder", "Device", "RatchetSession", "Outbox", "ProcessedEnvelope", "SyncCursor", "KeyValue", "TransportConfig"
    ]

    private let connection: SQLiteDatabase
    private var inTransaction = false

    init(path: String) throws {
        connection = try SQLiteDatabase(path: path)
        try connection.executeScript("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA secure_delete=ON;")
        try connection.transaction {
            if try existingTables().isEmpty { try connection.executeScript(Self.schema + "PRAGMA user_version=1;") }
        }
        for table in Self.tables {
            _ = try connection.query("SELECT * FROM \(table) LIMIT 0") { _ in () }
        }
    }

    func close() throws {
        try connection.close()
    }

    func transaction<Result>(_ body: () throws -> Result) throws -> Result {
        if inTransaction { return try body() }
        inTransaction = true
        defer { inTransaction = false }
        return try connection.transaction(body)
    }

    func records(_ table: RecordTable, includingDeleted: Bool) throws -> [RecordRow] {
        let filter = includingDeleted ? "" : " WHERE deleted = 0"
        return try connection.query("SELECT \(Self.recordColumns) FROM \(table.rawValue)\(filter)", [], Self.record)
    }

    func records(_ table: RecordTable, changedSince updatedAt: Int64) throws -> [RecordRow] {
        try connection.query(
            "SELECT \(Self.recordColumns) FROM \(table.rawValue) WHERE updatedAt > ? ORDER BY updatedAt ASC",
            [.integer(updatedAt)],
            Self.record
        )
    }

    func upsert(_ row: RecordRow, into table: RecordTable) throws {
        try connection.execute(
            "INSERT OR REPLACE INTO \(table.rawValue)(\(Self.recordColumns)) VALUES (?, ?, ?, ?, ?, ?, ?)",
            [
                .text(row.id), .blob(row.payload), .integer(row.revision), .integer(row.createdAt),
                .integer(row.updatedAt), .text(row.updatedBy), .integer(row.deleted ? 1 : 0)
            ]
        )
    }

    func value(_ key: String) throws -> Data? {
        try connection.query("SELECT value FROM KeyValue WHERE key = ?", [.text(key)]) { $0.blob(0) }.first
    }

    func setValue(_ value: Data, for key: String) throws {
        try connection.execute("INSERT OR REPLACE INTO KeyValue(key, value) VALUES (?, ?)", [.text(key), .blob(value)])
    }

    func removeValue(_ key: String) throws {
        try connection.execute("DELETE FROM KeyValue WHERE key = ?", [.text(key)])
    }

    func isTransportEnabled(_ transport: TransportKind) throws -> Bool {
        try connection.query("SELECT enabled FROM TransportConfig WHERE name = ?", [.text(transport.rawValue)]) { $0.integer(0) != 0 }
            .first ?? true
    }

    func setTransport(_ transport: TransportKind, enabled: Bool) throws {
        let settings = try connection.query(
            "SELECT settings FROM TransportConfig WHERE name = ?", [.text(transport.rawValue)]
        ) { $0.blob(0) }.first ?? Data()
        try connection.execute(
            "INSERT OR REPLACE INTO TransportConfig(name, enabled, settings) VALUES (?, ?, ?)",
            [.text(transport.rawValue), .integer(enabled ? 1 : 0), .blob(settings)]
        )
    }

    func record(_ id: String, in table: RecordTable) throws -> RecordRow? {
        try connection.query("SELECT \(Self.recordColumns) FROM \(table.rawValue) WHERE id = ?", [.text(id)], Self.record).first
    }

    func cursor(_ deviceId: String) throws -> SyncCursor {
        try connection.query(
            "SELECT lastPulledRevision, lastPushedRevision FROM SyncCursor WHERE deviceId = ?", [.text(deviceId)]
        ) { SyncCursor(pulled: $0.integer(0), pushed: $0.integer(1)) }.first ?? SyncCursor(pulled: 0, pushed: 0)
    }

    func setCursor(_ cursor: SyncCursor, for deviceId: String) throws {
        try connection.execute(
            "INSERT OR REPLACE INTO SyncCursor(deviceId, lastPulledRevision, lastPushedRevision) VALUES (?, ?, ?)",
            [.text(deviceId), .integer(cursor.pulled), .integer(cursor.pushed)]
        )
    }

    func reopenCursors(before updatedAt: Int64, except deviceId: String = "") throws {
        try connection.execute(
            "UPDATE SyncCursor SET lastPushedRevision = ? WHERE lastPushedRevision >= ? AND deviceId != ?",
            [.integer(updatedAt - 1), .integer(updatedAt), .text(deviceId)]
        )
    }

    func isProcessed(_ envelopeId: String) throws -> Bool {
        try !connection.query("SELECT 1 FROM ProcessedEnvelope WHERE envelopeId = ?", [.text(envelopeId)]) { _ in () }.isEmpty
    }

    func markProcessed(_ envelopeId: String, from deviceId: String, at moment: Int64) throws {
        try connection.execute(
            "INSERT OR REPLACE INTO ProcessedEnvelope(envelopeId, deviceId, processedAt) VALUES (?, ?, ?)",
            [.text(envelopeId), .text(deviceId), .integer(moment)]
        )
    }

    func removeRatchetSession(_ deviceId: String) throws {
        try connection.execute("DELETE FROM RatchetSession WHERE deviceId = ?", [.text(deviceId)])
    }

    func device(_ id: String) throws -> DeviceRow? {
        try devices("WHERE id = ?", [.text(id)]).first
    }

    func devices() throws -> [DeviceRow] {
        try devices("", [])
    }

    private func devices(_ filter: String, _ values: [SQLiteValue]) throws -> [DeviceRow] {
        try connection.query("SELECT \(Self.deviceColumns) FROM Device \(filter)", values) { row in
            DeviceRow(
                id: row.text(0),
                label: row.text(1),
                platform: row.text(2),
                signingKey: row.blob(3),
                agreementKey: row.blob(4),
                sealedRootKey: row.blob(5),
                isInitiator: row.integer(6) != 0,
                onionAddress: row.optionalText(7),
                lanAddress: row.optionalText(8),
                pairedAt: row.integer(9),
                lastSyncedAt: row.integer(10),
                revoked: row.integer(11) != 0,
                keyGeneration: Int(row.integer(12))
            )
        }
    }

    func upsert(_ device: DeviceRow) throws {
        try connection.execute(
            "INSERT OR REPLACE INTO Device(\(Self.deviceColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            [
                .text(device.id), .text(device.label), .text(device.platform), .blob(device.signingKey),
                .blob(device.agreementKey), .blob(device.sealedRootKey), .integer(device.isInitiator ? 1 : 0),
                device.onionAddress.map(SQLiteValue.text) ?? .null, device.lanAddress.map(SQLiteValue.text) ?? .null,
                .integer(device.pairedAt), .integer(device.lastSyncedAt), .integer(device.revoked ? 1 : 0),
                .integer(Int64(device.keyGeneration))
            ]
        )
    }

    func ratchetSession(_ deviceId: String) throws -> (state: Data, updatedAt: Int64)? {
        try connection.query("SELECT state, updatedAt FROM RatchetSession WHERE deviceId = ?", [.text(deviceId)]) {
            (state: $0.blob(0), updatedAt: $0.integer(1))
        }.first
    }

    func setRatchetSession(_ state: Data, updatedAt: Int64, for deviceId: String) throws {
        try connection.execute(
            "INSERT OR REPLACE INTO RatchetSession(deviceId, state, updatedAt) VALUES (?, ?, ?)",
            [.text(deviceId), .blob(state), .integer(updatedAt)]
        )
    }

    func clear() throws {
        try transaction {
            for table in Self.tables { try connection.execute("DELETE FROM \(table)") }
        }
    }

    private func existingTables() throws -> [String] {
        try connection.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'") { $0.text(0) }
    }

    private static func record(_ row: SQLiteRow) -> RecordRow {
        RecordRow(
            id: row.text(0),
            payload: row.blob(1),
            revision: row.integer(2),
            createdAt: row.integer(3),
            updatedAt: row.integer(4),
            updatedBy: row.text(5),
            deleted: row.integer(6) != 0
        )
    }
}
