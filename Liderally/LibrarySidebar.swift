import SwiftUI

/// The library window's sidebar: the videos Liderally plays, then the user's collections.
struct LibrarySidebar: View {
    @Environment(LibraryStore.self) private var store
    @AppStorage("librarySidebarShowsCollections") private var showsCollections = true

    var body: some View {
        @Bindable var store = store
        let counts = store.counts
        List(selection: $store.sidebarSelection) {
            Section("Library") {
                row(Text("All Videos"), symbol: "film.stack", count: counts.all, tag: .allVideos)
                Label("Light/Dark Pairs", image: .lightDarkPair)
                    .badge(counts.pairs)
                    .tag(LibrarySection.lightDarkPairs)
                row(Text("In Use"), symbol: "play.rectangle", count: counts.inUse, tag: .inUse)
            }

            Section(isExpanded: $showsCollections) {
                ForEach(store.collections) { collection in
                    CollectionRow(collection: collection, count: counts.collections[collection.id] ?? 0)
                        .tag(LibrarySection.collection(collection.id))
                        .collectionDropTarget(collection.id, store: store)
                }
            } header: {
                Text("Collections")
                    .contextMenu {
                        Button("New Collection") { store.newCollection() }
                    }
            }
            .sectionActions {
                Button("New Collection", systemImage: "plus.circle") { store.newCollection() }
            }
        }
        .listStyle(.sidebar)
        // A list-wide menu, so a double-click or Return on a collection renames it.
        .contextMenu(forSelectionType: LibrarySection.self) { sections in
            menu(for: sections.first)
        } primaryAction: { sections in
            if case let .collection(id) = sections.first {
                store.editingCollection = id
            }
        }
        .onChange(of: store.editingCollection) { _, editing in
            if editing != nil {
                showsCollections = true
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
    }

    @ViewBuilder
    private func menu(for section: LibrarySection?) -> some View {
        switch section {
        case let .collection(id):
            if let collection = store.collections.first(where: { $0.id == id }) {
                Button("Rename") { store.editingCollection = id }
                Divider()
                Button("Delete Collection…", role: .destructive) { store.deletingCollection = collection }
            }
        case nil:
            Button("New Collection") { store.newCollection() }
        default:
            EmptyView()
        }
    }

    /// A sidebar row. A count of zero shows no badge.
    private func row(_ title: Text, symbol: String, count: Int, tag: LibrarySection) -> some View {
        Label { title } icon: { Image(systemName: symbol) }
            .badge(count)
            .tag(tag)
    }

    private var bottomBar: some View {
        HStack {
            Menu {
                Button("Add Video…") { store.addVideo() }
                Button("New Collection") { store.newCollection() }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Add")
            .help("Add a video or a collection")
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// A collection in the sidebar, whose name is edited in place.
private struct CollectionRow: View {
    let collection: VideoCollection
    let count: Int

    @Environment(LibraryStore.self) private var store
    @FocusState private var isFocused: Bool
    @State private var draft = ""

    private var isEditing: Bool {
        store.editingCollection == collection.id
    }

    var body: some View {
        Label {
            if isEditing {
                TextField("Name", text: $draft)
                    .labelsHidden()
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onExitCommand { store.editingCollection = nil }
                    .onChange(of: isFocused) { _, focused in
                        if !focused {
                            commit()
                        }
                    }
                    .task {
                        draft = collection.name
                        isFocused = true
                    }
            } else {
                Text(verbatim: collection.name)
            }
        } icon: {
            CollectionCover(url: store.coverURL(of: collection), revision: store.revision)
        }
        .badge(isEditing ? 0 : count)
    }

    private func commit() {
        guard isEditing else { return }
        store.renameCollection(collection.id, to: draft)
    }
}

/// A collection's icon: its first video's thumbnail, square, like an album in Photos.
private struct CollectionCover: View {
    let url: URL?
    let revision: Int

    @Environment(\.sidebarRowSize) private var rowSize
    @State private var image: NSImage?

    private var side: CGFloat {
        switch rowSize {
        case .small: 16
        case .large: 24
        default: 20
        }
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: side / 5, style: .continuous))
            } else {
                Image(systemName: "rectangle.stack")
            }
        }
        .task(id: ThumbnailKey(url: url, revision: revision)) {
            image = ThumbnailCache.cached(url)
            if image == nil {
                image = await ThumbnailCache.image(at: url)
            }
        }
    }
}
