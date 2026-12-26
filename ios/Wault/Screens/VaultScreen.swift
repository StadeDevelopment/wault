import StadeUI
import SwiftUI
import WaultKit

enum VaultFilter: Hashable {
    case favorites
    case folder(String)
}

struct EditorRequest: Identifiable {
    let id = UUID()
    var item: VaultItem?
    var type = ItemType.login
    var folderId: String?
}

struct VaultScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    @State private var selected: String?
    @State private var query = ""
    @State private var editor: EditorRequest?
    @State private var folderEditor: FolderEditorRequest?

    private var unfiled: [VaultItem] {
        let known = Set(model.snapshot.folders.map(\.id))
        return model.snapshot.items.filter { item in item.folderId.map { !known.contains($0) } ?? true }
    }

    private var favorites: [VaultItem] { model.snapshot.items.filter(\.favorite) }

    var body: some View {
        Group {
            if width == .regular {
                NavigationSplitView {
                    browser
                        .environment(\.itemSelection, $selected)
                        .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 460)
                } detail: {
                    if let selected, model.snapshot.items.contains(where: { $0.id == selected }) {
                        NavigationStack { ItemDetailScreen(id: selected) }.id(selected)
                    } else {
                        Screen {
                            StadeEmptyState(systemImage: "sidebar.left", title: model.strings(.selectItem), message: "")
                        }
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                browser
            }
        }
        .sheet(item: $editor) { ItemEditor(request: $0) }
        .sheet(item: $folderEditor) { FolderEditor(request: $0) }
    }

    private var browser: some View {
        NavigationStack {
            Screen {
                if query.isBlank { browse } else { results }
            }
            .navigationTitle(model.strings(.tabVault))
            .searchable(text: $query, prompt: model.strings(.search))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.lockNow() } label: { Image(systemName: "lock.fill") }
                        .accessibilityLabel(model.strings(.lockNow))
                        .accessibilityIdentifier("lockNow")
                }
                ToolbarItem(placement: .topBarTrailing) { CreateMenu(editor: $editor, folderEditor: $folderEditor) }
            }
            .navigationDestination(for: VaultFilter.self) { FolderScreen(filter: $0) }
            .navigationDestination(for: String.self) { ItemDetailScreen(id: $0) }
        }
    }

    @ViewBuilder private var browse: some View {
        if model.snapshot.undecodableCount > 0 {
            ErrorText(text: model.strings.plural(.undecodableItems, model.snapshot.undecodableCount)).padding(12)
        }
        let folders = model.snapshot.folders
        let hasFavorites = !favorites.isEmpty
        let count = folders.count + (hasFavorites ? 1 : 0)
        if count > 0 { StadeSectionLabel(model.strings(.folders)) }
        if hasFavorites {
            NavigationLink(value: VaultFilter.favorites) {
                StadeRow(
                    title: model.strings(.favorites), subtitle: model.strings.plural(.itemCount, favorites.count),
                    systemImage: "star.fill", imageTint: StadeSignal.favorite, position: .at(0, of: count)
                ) { Chevron() }
            }
            .buttonStyle(StadePressStyle())
        }
        ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
            NavigationLink(value: VaultFilter.folder(folder.id)) {
                StadeRow(
                    title: folder.name,
                    subtitle: model.strings.plural(.itemCount, model.snapshot.items.count { $0.folderId == folder.id }),
                    systemImage: FolderSymbol(id: folder.icon).systemImage,
                    position: .at(index + (hasFavorites ? 1 : 0), of: count)
                ) { Chevron() }
            }
            .buttonStyle(StadePressStyle())
        }
        if !unfiled.isEmpty {
            StadeSectionLabel(model.strings(count > 0 ? .noFolder : .allItems))
            ItemRows(items: unfiled)
        } else if count == 0 {
            StadeEmptyState(
                systemImage: "lock.square.stack", title: model.strings(.vaultEmptyTitle), message: model.strings(.vaultEmptyBody)
            )
        }
    }

    @ViewBuilder private var results: some View {
        let found = ItemSearch.filter(model.snapshot.items, query: query)
        if found.isEmpty {
            StadeEmptyState(systemImage: "magnifyingglass", title: model.strings(.noResults), message: query)
        } else {
            ItemRows(items: found).padding(.top, 0)
        }
    }
}

extension EnvironmentValues {
    @Entry var itemSelection: Binding<String?>?
}

struct ItemRows: View {
    @Environment(\.itemSelection) private var selection
    let items: [VaultItem]

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            let position = GroupPosition.at(index, of: items.count)
            if let selection {
                Button { selection.wrappedValue = item.id } label: { ItemRow(item: item, position: position) }
                    .buttonStyle(StadePressStyle())
                    .accessibilityAddTraits(selection.wrappedValue == item.id ? .isSelected : [])
            } else {
                NavigationLink(value: item.id) { ItemRow(item: item, position: position) }
                    .buttonStyle(StadePressStyle())
            }
        }
    }
}

private struct ItemRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.itemSelection) private var selection
    @Environment(\.stadePalette) private var palette
    let item: VaultItem
    let position: GroupPosition

    var body: some View {
        StadeRow(title: item.displayTitle, subtitle: item.subtitle, systemImage: item.type.symbol, position: position) {
            if item.favorite {
                Image(systemName: "star.fill")
                    .font(.footnote)
                    .foregroundStyle(StadeSignal.favorite)
                    .accessibilityLabel(model.strings(.favorites))
            }
        }
        .overlay {
            if selection?.wrappedValue == item.id { position.shape.strokeBorder(palette.primary.color, lineWidth: 2) }
        }
    }
}

private struct CreateMenu: View {
    @Environment(AppModel.self) private var model
    @Binding var editor: EditorRequest?
    @Binding var folderEditor: FolderEditorRequest?

    var body: some View {
        Menu {
            Section(model.strings(.createMenuTitle)) {
                ForEach([ItemType.login, .authenticator, .card, .note, .identity, .sshKey], id: \.self) { type in
                    Button { editor = EditorRequest(type: type) } label: {
                        Label(model.strings(type.label), systemImage: type.symbol)
                    }
                }
            }
            Button { folderEditor = FolderEditorRequest() } label: {
                Label(model.strings(.newFolder), systemImage: "folder.badge.plus")
            }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel(model.strings(.addItem))
        .accessibilityIdentifier("addItem")
    }
}

struct FolderScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var folderEditor: FolderEditorRequest?
    let filter: VaultFilter

    private var folder: Folder? {
        guard case .folder(let id) = filter else { return nil }
        return model.snapshot.folders.first { $0.id == id }
    }

    private var items: [VaultItem] {
        switch filter {
        case .favorites: model.snapshot.items.filter(\.favorite)
        case .folder(let id): model.snapshot.items.filter { $0.folderId == id }
        }
    }

    var body: some View {
        Screen {
            if items.isEmpty {
                StadeEmptyState(systemImage: "folder", title: model.strings(.vaultEmptyTitle), message: model.strings(.vaultEmptyBody))
            } else {
                ItemRows(items: items)
            }
        }
        .navigationTitle(folder?.name ?? model.strings(.favorites))
        .toolbar {
            if let folder {
                Button { folderEditor = FolderEditorRequest(folder: folder) } label: { Image(systemName: "pencil") }
                    .accessibilityLabel(model.strings(.editFolder))
            }
        }
        .sheet(item: $folderEditor) { FolderEditor(request: $0) }
        .onChange(of: folder == nil) { _, missing in
            if missing, filter != .favorites { dismiss() }
        }
    }
}

struct FolderEditorRequest: Identifiable {
    let id = UUID()
    var folder: Folder?
}

struct FolderEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.stadePalette) private var palette
    @State private var name: String
    @State private var icon: FolderSymbol
    @State private var confirmsDelete = false
    private let folder: Folder?

    init(request: FolderEditorRequest) {
        folder = request.folder
        _name = State(initialValue: request.folder?.name ?? "")
        _icon = State(initialValue: FolderSymbol(id: request.folder?.icon ?? ""))
    }

    var body: some View {
        NavigationStack {
            Screen {
                FieldText(title: model.strings(.folderName), text: $name, identifier: "folderName", capitalization: .sentences)
                    .padding(.top, 12)
                StadeSectionLabel(model.strings(.folderIcon))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 12)], spacing: 12) {
                    ForEach(FolderSymbol.allCases, id: \.self) { symbol in
                        Button { icon = symbol } label: {
                            Image(systemName: symbol.systemImage)
                                .frame(width: 56, height: 56)
                                .foregroundStyle(icon == symbol ? palette.onPrimary.color : palette.onBackground.color)
                                .background(icon == symbol ? palette.primary.color : palette.surfaceContainer.color, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(model.strings(symbol.label))
                        .accessibilityAddTraits(icon == symbol ? .isSelected : [])
                    }
                }
                .sensoryFeedback(.selection, trigger: icon)
                if folder != nil {
                    Button(model.strings(.deleteFolder)) { confirmsDelete = true }
                        .buttonStyle(StadeFilledButtonStyle(.destructive))
                        .padding(.top, 32)
                }
            }
            .navigationTitle(model.strings(folder == nil ? .newFolder : .editFolder))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(model.strings(.cancel)) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.strings(.save), action: save).disabled(name.isBlank).accessibilityIdentifier("save")
                }
            }
            .alert(model.strings(.deleteFolder), isPresented: $confirmsDelete) {
                Button(model.strings(.delete), role: .destructive) {
                    guard let folder else { return }
                    submit(.delete(id: folder.id))
                }
                Button(model.strings(.cancel), role: .cancel) {}
            } message: {
                Text(model.strings(.deleteFolderBody))
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        submit(folder.map { .update(id: $0.id, name: name, icon: icon.rawValue) } ?? .create(name: name, icon: icon.rawValue))
    }

    private func submit(_ change: FolderChange) {
        Task {
            if await model.perform({ try await $0.apply(change); return true }) == true { dismiss() }
        }
    }
}
