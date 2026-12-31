import StadeUI
import SwiftUI
import WaultKit

struct VaultScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.homeBarClearance) private var clearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var searches = false
    @State private var menuIsOpen = false
    @State private var createsFolder = false
    @State private var editsFolder = false

    private var isSearching: Bool { searches && !query.isBlank }
    private var folders: [Folder] { model.snapshot.folders }
    private var favorites: [VaultItem] { model.snapshot.items.filter(\.favorite) }

    private var unfiled: [VaultItem] {
        let known = Set(folders.map(\.id))
        return model.snapshot.items.filter { item in item.folderId.map { !known.contains($0) } ?? true }
    }

    private var folder: Folder? {
        guard case .folder(let id) = model.filter else { return nil }
        return folders.first { $0.id == id }
    }

    private var title: String {
        if isSearching { return model.strings(.search) }
        if model.filter == .favorites { return model.strings(.favorites) }
        return folder?.name ?? model.strings(.tabVault)
    }

    private var onBack: (() -> Void)? {
        guard model.filter != nil || isSearching else { return nil }
        return { leave() }
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                header
                if searches {
                    OutlinedField(title: model.strings(.search), text: $query, identifier: "searchField", submitLabel: .search)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Page { rows.padding(.top, 8) }.clipped()
            }
            .frame(maxWidth: 672)
            .accessibilityHidden(menuIsOpen)
            CreateMenu(isOpen: $menuIsOpen, actions: actions, bottom: clearance + 16)
        }
        .onChange(of: folder == nil) { _, isMissing in
            if isMissing, model.filter != .favorites { model.filter = nil }
        }
        .dialog(isPresented: $createsFolder) { FolderDialog(isPresented: $createsFolder, folder: nil) }
        .dialog(isPresented: $editsFolder) { FolderDialog(isPresented: $editsFolder, folder: folder) }
    }

    private var header: some View {
        TitleRow(title: title, onBack: onBack) {
            if folder != nil {
                CircleIconButton(icon: .edit, label: model.strings(.editFolder), identifier: "editFolder") { editsFolder = true }
            }
            CircleIconButton(icon: .search, label: model.strings(.search), identifier: "search") { toggleSearch() }
            CircleIconButton(icon: .lock, label: model.strings(.lockNow), identifier: "lockNow") { model.lockNow() }
        }
    }

    private func toggleSearch() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            searches.toggle()
            if !searches { query = "" }
        }
    }

    private var actions: [CreateAction] {
        [ItemType.login, .card, .note, .identity, .sshKey].map { type in
            CreateAction(label: model.strings(type.label), icon: type.icon) { model.open(.edit(EditorRequest(type: type))) }
        } + [CreateAction(label: model.strings(.newFolder), icon: .createNewFolder) { createsFolder = true }]
    }

    private func leave() {
        model.filter = nil
        searches = false
        query = ""
    }

    @ViewBuilder private var rows: some View {
        if isSearching {
            let found = ItemSearch.filter(model.snapshot.items, query: query)
            if found.isEmpty {
                EmptyMessage(title: model.strings(.noResults), message: query)
            } else {
                SectionLabel(model.strings(.search), top: 8)
                ItemRows(items: found)
            }
        } else if let filter = model.filter {
            let scoped = filter == .favorites ? favorites : model.snapshot.items.filter { $0.folderId == folder?.id }
            if scoped.isEmpty { empty } else { ItemRows(items: scoped) }
        } else {
            browse
        }
    }

    private var empty: some View {
        EmptyMessage(title: model.strings(.vaultEmptyTitle), message: model.strings(.vaultEmptyBody))
    }

    @ViewBuilder private var browse: some View {
        if model.snapshot.undecodableCount > 0 {
            ErrorText(text: model.strings.plural(.undecodableItems, model.snapshot.undecodableCount)).padding(12)
        }
        let first = favorites.isEmpty ? 0 : 1
        let count = folders.count + first
        if count > 0 {
            SectionLabel(model.strings(.folders), top: 8)
            RowGroup {
                if first == 1 {
                    RowButton(
                        title: model.strings(.favorites), subtitle: model.strings.plural(.itemCount, favorites.count),
                        icon: .star, tint: StadeSignal.favorite, position: .at(0, of: count)
                    ) { model.filter = .favorites }
                }
                ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                    RowButton(
                        title: folder.name,
                        subtitle: model.strings.plural(.itemCount, model.snapshot.items.count { $0.folderId == folder.id }),
                        icon: FolderSymbol(id: folder.icon).icon, position: .at(index + first, of: count)
                    ) { model.filter = .folder(folder.id) }
                }
            }
            .padding(.bottom, 16)
        }
        if !unfiled.isEmpty {
            SectionLabel(model.strings(.noFolder), top: 8)
            ItemRows(items: unfiled)
        } else if count == 0 {
            empty
        }
    }
}

struct ItemRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let items: [VaultItem]

    var body: some View {
        LazyVStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let position = GroupPosition.at(index, of: items.count)
                let isOpen = model.path.first == .item(item.id)
                RowButton(title: item.displayTitle, subtitle: item.subtitle, icon: item.type.icon, position: position) {
                    model.open(.item(item.id))
                }
                .overlay { if isOpen { position.outline(pressed: false).strokeBorder(palette.primary.color, lineWidth: 2) } }
                .accessibilityAddTraits(isOpen ? .isSelected : [])
            }
        }
    }
}

struct FolderDialog: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Binding private var isPresented: Bool
    @State private var name: String
    @State private var symbol: FolderSymbol
    @State private var confirmsDelete = false
    private let folder: Folder?

    init(isPresented: Binding<Bool>, folder: Folder?) {
        _isPresented = isPresented
        _name = State(initialValue: folder?.name ?? "")
        _symbol = State(initialValue: FolderSymbol(id: folder?.icon ?? ""))
        self.folder = folder
    }

    var body: some View {
        if confirmsDelete, let folder {
            AlertCard(title: model.strings(.deleteFolder)) { Text(model.strings(.deleteFolderBody)) } actions: {
                Button(model.strings(.cancel)) { confirmsDelete = false }.accessibilityIdentifier("dialogCancel")
                Button(model.strings(.delete)) { submit(.delete(id: folder.id)) }
                    .buttonStyle(.action(.textDestructive))
                    .accessibilityIdentifier("dialogConfirm")
            }
        } else {
            editor
        }
    }

    private var editor: some View {
        AlertCard(title: model.strings(folder == nil ? .newFolder : .editFolder)) {
            VStack(alignment: .leading, spacing: 16) {
                OutlinedField(title: model.strings(.folderName), text: $name, identifier: "folderName", capitalization: .sentences)
                Text(model.strings(.folderIcon)).typography(.labelLarge)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(FolderSymbol.allCases, id: \.self) { choice in
                        let isSelected = symbol == choice
                        Button { symbol = choice } label: {
                            Icon(choice.icon)
                                .foregroundStyle(isSelected ? palette.onPrimary.color : palette.onSurfaceVariant.color)
                                .frame(width: 48, height: 48)
                                .background(isSelected ? palette.primary.color : palette.surfaceContainerHighest.color, in: Circle())
                        }
                        .buttonStyle(PressScaleStyle())
                        .accessibilityLabel(model.strings(choice.label))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .sensoryFeedback(.selection, trigger: symbol)
            }
        } actions: {
            if folder != nil {
                Button(model.strings(.delete)) { confirmsDelete = true }
                    .buttonStyle(.action(.textDestructive))
                    .accessibilityIdentifier("deleteFolder")
            }
            Button(model.strings(.cancel)) { isPresented = false }.accessibilityIdentifier("cancel")
            Button(model.strings(.save)) {
                submit(folder.map { .update(id: $0.id, name: name, icon: symbol.rawValue) } ?? .create(name: name, icon: symbol.rawValue))
            }
            .disabled(name.isBlank)
            .accessibilityIdentifier("save")
        }
    }

    private func submit(_ change: FolderChange) {
        Task {
            guard let saved = await model.perform({ try await $0.apply(change) }) else { return }
            if case .create = change, let saved { model.filter = .folder(saved.id) }
            isPresented = false
        }
    }
}
