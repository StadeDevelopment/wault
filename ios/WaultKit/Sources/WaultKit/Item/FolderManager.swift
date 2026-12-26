import Foundation

final class FolderManager {
    private let database: WaultDatabase
    private let vault: FileVault
    private let codec: ItemCodec
    private let crypto: WaultCrypto
    private let deviceId: () throws -> String
    private let now: () -> Int64

    private(set) var folders: [Folder] = []

    init(
        database: WaultDatabase,
        vault: FileVault,
        codec: ItemCodec,
        crypto: WaultCrypto,
        deviceId: @escaping () throws -> String,
        now: @escaping () -> Int64
    ) {
        self.database = database
        self.vault = vault
        self.codec = codec
        self.crypto = crypto
        self.deviceId = deviceId
        self.now = now
    }

    func clear() {
        folders = []
    }

    func load() throws {
        try resealTombstones()
        folders = Self.sorted(try database.records(.folder, includingDeleted: false).compactMap { row in
            guard let generation = codec.generation(of: row.payload),
                  let raw = try vault.withDataKey(generation: generation, { try? codec.openFolder(row.sealed, dataKey: $0) }) ?? nil
            else { return nil }
            let decoded = FolderPayload.decode(raw)
            return Folder(
                id: row.id,
                name: decoded.name,
                icon: decoded.icon,
                createdAt: row.createdAt,
                updatedAt: row.updatedAt,
                revision: row.revision,
                updatedBy: row.updatedBy
            )
        })
    }

    @discardableResult
    func create(name: String, icon: String) throws -> Folder {
        let moment = now()
        let folder = Folder(
            id: try crypto.randomIdentifier(),
            name: KotlinText.trimmed(name),
            icon: KotlinText.trimmed(icon),
            createdAt: moment,
            updatedAt: moment,
            revision: 1,
            updatedBy: try deviceId()
        )
        try persist(folder, payload: FolderPayload.encode(name: folder.name, icon: folder.icon), deleted: false)
        folders = Self.sorted(folders + [folder])
        return folder
    }

    @discardableResult
    func update(_ id: String, name: String, icon: String) throws -> Folder? {
        guard var folder = folders.first(where: { $0.id == id }) else { return nil }
        folder.name = KotlinText.trimmed(name)
        folder.icon = KotlinText.trimmed(icon)
        folder.updatedAt = now()
        folder.revision += 1
        folder.updatedBy = try deviceId()
        try persist(folder, payload: FolderPayload.encode(name: folder.name, icon: folder.icon), deleted: false)
        folders = Self.sorted(folders.map { $0.id == id ? folder : $0 })
        return folder
    }

    func delete(_ id: String) throws {
        guard var folder = folders.first(where: { $0.id == id }) else { return }
        folder.updatedAt = now()
        folder.revision += 1
        folder.updatedBy = try deviceId()
        try persist(folder, payload: "", deleted: true)
        folders.removeAll { $0.id == id }
    }

    private func persist(_ folder: Folder, payload: String, deleted: Bool) throws {
        let generation = vault.keyGeneration
        let sealed = try vault.withDataKey {
            try codec.sealFolder(payload, id: folder.id, revision: folder.revision, dataKey: $0, generation: generation)
        }
        try database.transaction {
            try database.upsert(
                RecordRow(
                    id: folder.id,
                    payload: sealed,
                    revision: folder.revision,
                    createdAt: folder.createdAt,
                    updatedAt: folder.updatedAt,
                    updatedBy: folder.updatedBy,
                    deleted: deleted
                ),
                into: .folder
            )
            try database.reopenCursors(before: folder.updatedAt)
        }
    }

    private func resealTombstones() throws {
        let generation = vault.keyGeneration
        try database.transaction {
            for var row in try database.records(.folder, includingDeleted: true)
            where row.deleted && codec.generation(of: row.payload) != generation {
                row.payload = try vault.withDataKey {
                    try codec.sealFolder("", id: row.id, revision: row.revision, dataKey: $0, generation: generation)
                }
                try database.upsert(row, into: .folder)
            }
        }
    }

    private static func sorted(_ folders: [Folder]) -> [Folder] {
        folders.sorted { KotlinText.precedes($0.name.lowercased(), $1.name.lowercased()) }
    }
}
