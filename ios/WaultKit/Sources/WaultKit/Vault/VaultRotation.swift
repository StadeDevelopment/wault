import Foundation
import StadeCrypto

struct RotationReport: Equatable {
    let previousGeneration: Int
    let newGeneration: Int
    var items = 0
    var folders = 0
    var devices = 0
    var sessions = 0
    var failures: [String] = []

    var succeeded: Bool { failures.isEmpty }
}

struct VaultRotation {
    let database: WaultDatabase
    let vault: FileVault
    let codec: ItemCodec
    let secretBox: SecretBox

    func rotate() throws -> RotationReport? {
        try vault.beginRotation().map(migrate)
    }

    func adopt(_ key: Data, generation: Int) throws -> RotationReport? {
        try vault.adoptRotatedKey(key, generation: generation).map(migrate)
    }

    func resumeIfPending() throws -> RotationReport? {
        try vault.pendingRotation.map(migrate)
    }

    private func migrate(_ handle: RotationHandle) throws -> RotationReport {
        var report = RotationReport(previousGeneration: handle.previousGeneration, newGeneration: handle.newGeneration)
        try database.transaction {
            for row in try database.records(.item, includingDeleted: true) {
                guard codec.generation(of: row.payload) != handle.newGeneration else { continue }
                guard let resealed = try reseal(item: row, handle.newGeneration) else {
                    report.failures.append("item:\(row.id)")
                    continue
                }
                try database.upsert(resealed, into: .item)
                report.items += 1
            }
            for row in try database.records(.folder, includingDeleted: true) {
                guard codec.generation(of: row.payload) != handle.newGeneration else { continue }
                guard let resealed = try reseal(folder: row, handle.newGeneration) else {
                    report.failures.append("folder:\(row.id)")
                    continue
                }
                try database.upsert(resealed, into: .folder)
                report.folders += 1
            }
            for key in LocalDeviceStore.sealedKeys {
                guard let sealed = try database.value(key) else { continue }
                if let resealed = try reseal(sealed, .deviceKeys, key, handle.newGeneration) {
                    try database.setValue(resealed, for: key)
                } else {
                    report.failures.append("kv:\(key)")
                }
            }
            for var device in try database.devices() {
                guard let root = try reseal(device.sealedRootKey, .deviceRoot, device.id, handle.newGeneration) else {
                    report.failures.append("device:\(device.id)")
                    continue
                }
                device.sealedRootKey = root
                try database.upsert(device)
                report.devices += 1
                guard let session = try database.ratchetSession(device.id) else { continue }
                if let state = try reseal(session.state, .ratchetState, device.id, handle.newGeneration) {
                    try database.setRatchetSession(state, updatedAt: session.updatedAt, for: device.id)
                    report.sessions += 1
                } else {
                    report.failures.append("session:\(device.id)")
                }
            }
        }
        if report.succeeded { try vault.completeRotation() }
        return report
    }

    private func reseal(item row: RecordRow, _ generation: Int) throws -> RecordRow? {
        guard let current = codec.generation(of: row.payload),
              let body = try vault.withDataKey(generation: current, { try? codec.openItem(row.sealed, dataKey: $0) }) ?? nil
        else { return nil }
        var updated = row
        updated.payload = try vault.withDataKey {
            try codec.sealItem(VaultItem(row, body), dataKey: $0, generation: generation)
        }
        return updated
    }

    private func reseal(folder row: RecordRow, _ generation: Int) throws -> RecordRow? {
        guard let name = try row.deleted ? "" : folderName(row) else { return nil }
        var updated = row
        updated.payload = try vault.withDataKey {
            try codec.sealFolder(name, id: row.id, revision: row.revision, dataKey: $0, generation: generation)
        }
        return updated
    }

    private func folderName(_ row: RecordRow) throws -> String? {
        guard let current = codec.generation(of: row.payload) else { return nil }
        return try vault.withDataKey(generation: current) { try? codec.openFolder(row.sealed, dataKey: $0) } ?? nil
    }

    private func reseal(_ sealed: Data, _ domain: SecretDomain, _ label: String, _ generation: Int) throws -> Data? {
        guard let current = Envelope(sealed)?.generation else { return nil }
        if current == generation { return sealed }
        guard var plaintext = try vault.withDataKey(generation: current, {
            secretBox.open(sealed, dataKey: $0, domain: domain, label: label)
        }) ?? nil else { return nil }
        defer { plaintext.erase() }
        return try vault.withDataKey {
            try secretBox.seal(plaintext, dataKey: $0, generation: generation, domain: domain, label: label)
        }
    }
}

extension VaultItem {
    init(_ row: RecordRow, _ body: ItemBody) {
        self.init(
            id: row.id,
            content: body.content,
            folderId: body.folderId,
            favorite: body.favorite,
            createdAt: row.createdAt,
            updatedAt: row.updatedAt,
            revision: row.revision,
            updatedBy: row.updatedBy,
            deleted: row.deleted
        )
    }
}
