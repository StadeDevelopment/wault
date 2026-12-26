import Foundation

final class ItemManager {
    private static let historyLimit = 20

    private let database: WaultDatabase
    private let vault: FileVault
    private let codec: ItemCodec
    private let crypto: WaultCrypto
    private let deviceId: () throws -> String
    private let now: () -> Int64

    private(set) var items: [VaultItem] = []
    private(set) var undecodable: [String] = []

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
        items = []
        undecodable = []
    }

    func load() throws {
        var decoded = [VaultItem]()
        var failures = [String]()
        for row in try database.records(.item, includingDeleted: false) {
            guard let generation = codec.generation(of: row.payload),
                  let body = try vault.withDataKey(generation: generation, { try? codec.openItem(row.sealed, dataKey: $0) }) ?? nil
            else {
                failures.append(row.id)
                continue
            }
            decoded.append(VaultItem(row, body))
        }
        items = Self.sorted(decoded)
        undecodable = failures
    }

    func item(_ id: String) -> VaultItem? {
        items.first { $0.id == id }
    }

    @discardableResult
    func create(_ content: ItemContent, folderId: String? = nil, favorite: Bool = false) throws -> VaultItem {
        let moment = now()
        let item = VaultItem(
            id: try crypto.randomIdentifier(),
            content: content,
            folderId: folderId,
            favorite: favorite,
            createdAt: moment,
            updatedAt: moment,
            revision: 1,
            updatedBy: try deviceId()
        )
        try persist(item)
        items = Self.sorted(items + [item])
        return item
    }

    func createAll(_ bodies: [ItemBody]) throws -> Int {
        let before = items
        do {
            return try database.transaction {
                for body in bodies { try create(body.content, folderId: body.folderId, favorite: body.favorite) }
                return bodies.count
            }
        } catch {
            items = before
            throw error
        }
    }

    @discardableResult
    func update(_ id: String, _ transform: (inout VaultItem) -> Void) throws -> VaultItem? {
        guard let existing = item(id) else { return nil }
        var updated = existing
        transform(&updated)
        updated.updatedAt = now()
        updated.revision = existing.revision + 1
        updated.updatedBy = try deviceId()
        try persist(updated)
        items = Self.sorted(items.map { $0.id == id ? updated : $0 })
        return updated
    }

    @discardableResult
    func replaceContent(_ id: String, with content: ItemContent, folderId: String?) throws -> VaultItem? {
        let moment = now()
        return try update(id) { item in
            item.folderId = folderId
            guard case .login(let previous) = item.content, case .login(var next) = content,
                  previous.password != next.password
            else {
                item.content = content
                return
            }
            if !previous.password.isEmpty {
                let entry = PasswordHistoryEntry(password: previous.password, replacedAt: moment)
                next.passwordHistory = Array(([entry] + previous.passwordHistory).prefix(Self.historyLimit))
            }
            next.passwordChangedAt = moment
            item.content = .login(next)
        }
    }

    func delete(_ id: String) throws {
        guard let existing = item(id) else { return }
        var tombstone = existing
        tombstone.content = .note(NoteContent(title: ""))
        tombstone.revision = existing.revision + 1
        tombstone.updatedAt = now()
        tombstone.updatedBy = try deviceId()
        tombstone.deleted = true
        try persist(tombstone)
        items.removeAll { $0.id == id }
    }

    private func persist(_ item: VaultItem) throws {
        let generation = vault.keyGeneration
        let payload = try vault.withDataKey { try codec.sealItem(item, dataKey: $0, generation: generation) }
        try database.upsert(
            RecordRow(
                id: item.id,
                payload: payload,
                revision: item.revision,
                createdAt: item.createdAt,
                updatedAt: item.updatedAt,
                updatedBy: item.updatedBy,
                deleted: item.deleted
            ),
            into: .item
        )
        try database.reopenCursors(before: item.updatedAt)
    }

    private static func sorted(_ items: [VaultItem]) -> [VaultItem] {
        items.map { ($0, $0.title.lowercased()) }
            .sorted { KotlinText.precedes($0.1, $1.1) }
            .map(\.0)
    }
}
