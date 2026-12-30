import AVFoundation
import SwiftUI

// MARK: - Thumbnails

/// Thumbnails shared by every row and tile, so scrolling never decodes the same file
/// twice. A file is decoded as a thumbnail of ``maxPixels`` a side, whatever size it
/// claims, off the main actor.
nonisolated enum ThumbnailCache {
    static let maxPixels = 720
    /// NSCache is thread-safe: filled from the decode pool, read on the main actor.
    private nonisolated(unsafe) static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 400
        return cache
    }()

    /// The thumbnail if it was decoded before, for a first draw without a wait.
    static func cached(_ url: URL?) -> NSImage? {
        url.flatMap { unsafe cache.object(forKey: $0 as NSURL) }
    }

    @concurrent
    static func image(at url: URL?) async -> NSImage? {
        guard let url else { return nil }
        if let cached = unsafe cache.object(forKey: url as NSURL) {
            return cached
        }
        guard let image = thumbnail(at: url) else { return nil }
        unsafe cache.setObject(image, forKey: url as NSURL)
        return image
    }

    private static func thumbnail(at url: URL) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    static func removeAll() {
        unsafe cache.removeAllObjects()
    }
}

/// What a thumbnail load depends on: the file, and the library revision it was read at.
struct ThumbnailKey: Equatable {
    let url: URL?
    let revision: Int
}

/// A small 16:9 thumbnail for a table row.
struct RowThumbnail: View {
    let url: URL?
    let placeholder: String
    var revision = 0

    @State private var image: NSImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle()
                        .fill(.quaternary)
                        .overlay {
                            Image(systemName: placeholder)
                                .imageScale(.small)
                                .foregroundStyle(.tertiary)
                        }
                }
            }
            .frame(width: 48, height: 27)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .task(id: ThumbnailKey(url: url, revision: revision)) {
                image = ThumbnailCache.cached(url)
                if image == nil {
                    image = await ThumbnailCache.image(at: url)
                }
            }
    }
}

/// The same split poster and delayed, synchronized preview for grid tiles and table rows.
private struct LibraryPairThumbnail: View {
    let pair: VideoPairSelection
    let revision: Int

    @Environment(\.appearsActive) private var appearsActive
    @State private var isHovered = false
    @State private var isPlaying = false

    var body: some View {
        VideoPairPreview(selection: pair, swapped: pair.saved?.swapped == true, contentMode: .fill, isPlaying: isPlaying)
            .id(revision)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 && appearsActive }
            .onScrollVisibilityChange(threshold: 0.01) { visible in
                if !visible {
                    isHovered = false
                }
            }
            .onChange(of: appearsActive) {
                if !appearsActive {
                    isHovered = false
                }
            }
            .task(id: isHovered) {
                isPlaying = false
                guard isHovered else { return }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                isPlaying = true
            }
            .onDisappear {
                isHovered = false
                isPlaying = false
            }
    }
}

// MARK: - Videos

/// The library's videos as a sortable table or a grid of thumbnails.
struct VideoBrowser: View {
    let rows: [VideoRow]

    @Environment(LibraryStore.self) private var store
    @Environment(LiderallyManager.self) private var manager

    var body: some View {
        switch store.viewMode {
        case .list: table
        case .icons: LibraryGrid(tiles: tiles, selection: store.videoSelection)
        }
    }

    private var tiles: [LibraryTileModel] {
        let working = manager.isOptimizing ? manager.optimizingEntryID : nil
        return rows.map { row in
            let pair = store.pairs[row.id]
            let badge: LibraryTileModel.Badge? = if (pair?.id ?? row.id) == working {
                .working(
                    label: manager.isConverting ? String(localized: "Converting") : String(localized: "Optimizing"),
                    progress: manager.optimizationProgress,
                )
            } else if row.isInUse {
                .inUse
            } else {
                nil
            }
            return LibraryTileModel(
                id: row.id, title: row.name,
                image: row.isPair ? nil : VideoDeploymentService.thumbnailURL(for: row.id),
                video: row.isPair ? nil : VideoDeploymentService.videoURL(for: row.entry),
                placeholderSymbol: "film", badge: badge,
                help: row.isInUse ? String(localized: "In use as wallpaper") : "", isPair: row.isPair,
            )
        }
    }

    private var table: some View {
        @Bindable var store = store
        return Table(of: VideoRow.self, selection: $store.videoSelection, sortOrder: $store.videoSort) {
            TableColumn("Name", value: \.name) { row in
                HStack(spacing: 8) {
                    if let pair = store.pairs[row.id] {
                        LibraryPairThumbnail(pair: pair, revision: store.revision)
                            .frame(width: 48, height: 27)
                            .clipShape(.rect(cornerRadius: 4))
                            .accessibilityHidden(true)
                    } else {
                        RowThumbnail(
                            url: VideoDeploymentService.thumbnailURL(for: row.id), placeholder: "film",
                            revision: store.revision,
                        )
                    }
                    Text(row.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if row.isPair {
                        Image(.lightDarkPair)
                            .help("Light/Dark Pair")
                            .accessibilityLabel("Light/Dark Pair")
                    }
                    if row.isInUse {
                        Spacer(minLength: 4)
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                            .help("In use as wallpaper")
                            .accessibilityLabel("In use")
                    }
                }
            }
            .width(min: ColumnWidth.nameMin)
            TableColumn("Resolution", value: \.pixelCount) { row in
                Text(row.resolutionLabel)
            }
            .width(min: ColumnWidth.resolution, ideal: ColumnWidth.resolution, max: ColumnWidth.resolution * 2)
            TableColumn("Frame Rate", value: \.fps) { row in
                Text(row.fps > 0 ? "\(Int(row.fps.rounded())) fps" : "—")
            }
            .width(min: ColumnWidth.frameRate, ideal: ColumnWidth.frameRate, max: ColumnWidth.frameRate * 2)
            TableColumn("Duration", value: \.duration) { row in
                Text(Duration.seconds(row.duration).formatted(.time(pattern: .minuteSecond)))
                    .monospacedDigit()
            }
            .width(min: ColumnWidth.duration, ideal: ColumnWidth.duration, max: ColumnWidth.duration * 2)
            TableColumn("Size", value: \.fileSize) { row in
                Text(ByteCountFormatter.string(fromByteCount: row.fileSize, countStyle: .file))
                    .monospacedDigit()
            }
            .width(min: ColumnWidth.size, ideal: ColumnWidth.size, max: ColumnWidth.size * 2)
            TableColumn("Added", value: \.dateAdded) { row in
                Text(row.dateAdded, format: Date.FormatStyle(date: .numeric, time: .omitted))
                    .monospacedDigit()
            }
            .width(min: ColumnWidth.date, ideal: ColumnWidth.date, max: ColumnWidth.date * 2)
        } rows: {
            ForEach(rows) { row in
                TableRow(row)
                    .draggable(LibraryVideoItem(id: row.id))
            }
        }
        .clearsCollectionDropTarget(store)
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: String.self) { ids in
            LibraryItemMenu(ids: ids)
        } primaryAction: { ids in
            store.toggleQuickLook(ids.first)
        }
        .onKeyPress(.space) {
            store.toggleQuickLook()
            return .handled
        }
        .onDeleteCommand { store.requestDelete() }
        .revealsSelection(rows.first { store.videoSelection.contains($0.id) }?.id, in: store.section)
    }
}

/// Widths of the table columns beside Name, each wide enough for its header with the
/// sort indicator and for its longest value; Name takes the rest.
private enum ColumnWidth {
    static let nameMin: CGFloat = 160
    static let resolution: CGFloat = 96
    static let frameRate: CGFloat = 90
    static let duration: CGFloat = 76
    static let size: CGFloat = 80
    static let date: CGFloat = 92
}

extension View {
    /// Scroll the row or tile `id` into view when this appears and when the section
    /// changes, so switching views or places keeps the selection in sight.
    func revealsSelection(_ id: String?, in section: LibrarySection) -> some View {
        modifier(RevealSelection(id: id, section: section))
    }
}

private struct RevealSelection: ViewModifier {
    let id: String?
    let section: LibrarySection

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onAppear { reveal(proxy) }
                .onChange(of: section) { reveal(proxy) }
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        if let id {
            proxy.scrollTo(id)
        }
    }
}

// MARK: - Grid

/// Thumbnails at exactly the icon size, as many to a row as fit, with the leftover width
/// spread evenly between the columns like Finder's icon view. Arrow keys move the
/// selection and Space previews it.
struct LibraryGrid: View {
    let tiles: [LibraryTileModel]
    let selection: Set<String>

    @Environment(LibraryStore.self) private var store

    var body: some View {
        let size = CGFloat(store.iconSize)
        // The reader takes whatever width the split view leaves and has no minimum of its
        // own, so the grid never holds the column wider than the window can give it: a
        // browser that needs room for its columns makes the split view hide the sidebar
        // while the inspector opens. The column count follows the width in the same
        // layout pass.
        GeometryReader { proxy in
            LibraryGridColumns(
                tiles: tiles, selection: selection, tileWidth: size,
                columns: LibraryGridMetrics.columns(in: proxy.size.width, tileWidth: size),
            )
        }
    }
}

/// The grid at a column count. Its inputs change only when a column is gained or lost,
/// so resizing the window re-renders it only then.
private struct LibraryGridColumns: View {
    let tiles: [LibraryTileModel]
    let selection: Set<String>
    let tileWidth: CGFloat
    let columns: Int

    @Environment(LibraryStore.self) private var store
    @Environment(\.controlActiveState) private var controlActiveState
    @FocusState private var isFocused: Bool

    var body: some View {
        let isEmphasized = controlActiveState == .key
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: columns),
                    alignment: .leading,
                    spacing: LibraryGridMetrics.rowSpacing,
                ) {
                    ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                        CellPlacement(placement: LibraryGridMetrics.placement(ofColumn: index % columns, columns: columns)) {
                            LibraryTile(
                                model: tile, width: tileWidth,
                                isSelected: selection.contains(tile.id),
                                isEmphasized: isEmphasized, revision: store.revision,
                            )
                            .libraryVideoDragItem(tile.id, enabled: true)
                        }
                    }
                }
                .padding(LibraryGridMetrics.padding)
                .libraryVideoDragContainer(selection: selection, order: tiles.map(\.id), enabled: true)
                .clearsCollectionDropTarget(store)
            }
            .background {
                // A click on empty space clears the selection, as in Finder.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { store.clearSelection() }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .simultaneousGesture(TapGesture().onEnded { isFocused = true })
            .onKeyPress(.space) {
                store.toggleQuickLook()
                return .handled
            }
            .onMoveCommand { direction in
                if let id = store.moveSelection(direction, columns: columns) {
                    proxy.scrollTo(id)
                }
            }
            .onDeleteCommand { store.requestDelete() }
            .revealsSelection(tiles.first { selection.contains($0.id) }?.id, in: store.section)
        }
    }
}

/// Places its one subview across the width it is offered: at `placement` 0 against the
/// leading edge, at 1 against the trailing edge.
private struct CellPlacement: Layout {
    let placement: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let size = subview.sizeThatFits(.unspecified)
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard let subview = subviews.first else { return }
        let size = subview.sizeThatFits(.unspecified)
        subview.place(
            at: CGPoint(x: bounds.minX + (bounds.width - size.width) * placement, y: bounds.minY),
            proposal: ProposedViewSize(size),
        )
    }
}

// MARK: - Tile

/// A muted player that loops one file.
final class LoopingPlayer {
    let player: AVQueuePlayer
    private let looper: AVPlayerLooper

    init(url: URL) {
        let item = AVPlayerItem(url: url)
        player = AVQueuePlayer(playerItem: item)
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: item)
        player.play()
    }

    func stop() {
        looper.disableLooping()
        player.pause()
    }
}

/// One thumbnail and its name. A click selects it with Finder's modifier rules, a double
/// click opens Quick Look, and a video plays while the pointer rests on it.
struct LibraryTile: View {
    let model: LibraryTileModel
    let width: CGFloat
    let isSelected: Bool
    /// Whether the selection draws in the accent color: in the key window.
    let isEmphasized: Bool
    let revision: Int

    @Environment(LibraryStore.self) private var store
    @State private var image: NSImage?
    @State private var isHovered = false
    @State private var preview: LoopingPlayer?

    private enum Metrics {
        static let cornerRadius: CGFloat = 8
        static let ringWidth: CGFloat = 3
        /// The ring's outer edge from the thumbnail's: its width plus a 1-pt gap.
        static let ringOutset: CGFloat = ringWidth + 1
        static let badgeSize: CGFloat = 20
        static let badgeInset: CGFloat = 6
        static let hoverDelay: Duration = .milliseconds(350)
    }

    var body: some View {
        VStack(spacing: 6) {
            thumbnail
            Text(model.title)
                .font(.callout)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .foregroundStyle(titleStyle)
                .background(
                    isSelected ? selectionStyle : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous),
                )
        }
        .frame(width: width, alignment: .top)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .gesture(TapGesture(count: 2).onEnded { store.toggleQuickLook(model.id) })
        .simultaneousGesture(TapGesture().onEnded { store.click(model.id) })
        .contextMenu { LibraryItemMenu(clicked: model.id) }
        .help(model.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.title)
        .accessibilityValue(model.isPair ? Text("Light/Dark Pair") : Text(""))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.click(model.id) }
        .task(id: ThumbnailKey(url: model.image, revision: revision)) {
            image = ThumbnailCache.cached(model.image)
            if image == nil {
                image = await ThumbnailCache.image(at: model.image)
            }
        }
        .task(id: isHovered ? model.video : nil) {
            preview?.stop()
            preview = nil
            guard isHovered, let video = model.video else { return }
            try? await Task.sleep(for: Metrics.hoverDelay)
            guard !Task.isCancelled else { return }
            preview = LoopingPlayer(url: video)
        }
        .onDisappear {
            preview?.stop()
            preview = nil
        }
    }

    private var titleStyle: AnyShapeStyle {
        if isSelected {
            return isEmphasized ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)
        }
        return AnyShapeStyle(.primary)
    }

    /// The ring and title fill: the accent in the key window, gray elsewhere, like a
    /// table's selection.
    private var selectionStyle: AnyShapeStyle {
        isEmphasized
            ? AnyShapeStyle(Color.accentColor)
            : AnyShapeStyle(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
    }

    private var thumbnail: some View {
        ZStack {
            if model.isPair, let pair = store.pairs[model.id] {
                LibraryPairThumbnail(pair: pair, revision: revision)
            } else if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(.quaternary)
                Image(systemName: model.placeholderSymbol)
                    .font(.title2)
                    .foregroundStyle(.tertiary)
            }
            if !model.isPair, let preview {
                PlayerLayerView(player: preview.player)
            }
        }
        .frame(width: width, height: (width * 9 / 16).rounded())
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.5)
        }
        .overlay(alignment: .bottomTrailing) { badge }
        .overlay(alignment: .topTrailing) {
            if model.isPair {
                pill { Image(.lightDarkPair) }
            }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Metrics.cornerRadius + Metrics.ringOutset, style: .continuous)
                    .strokeBorder(selectionStyle, lineWidth: Metrics.ringWidth)
                    .padding(-Metrics.ringOutset)
            }
        }
    }

    @ViewBuilder
    private var badge: some View {
        switch model.badge {
        case .inUse:
            symbolBadge("checkmark", fill: AnyShapeStyle(Color.accentColor))
        case let .working(label, progress):
            pill {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .tint(.white)
                Text(verbatim: label)
            }
        case nil:
            EmptyView()
        }
    }

    private func symbolBadge(_ symbol: String, fill: AnyShapeStyle) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: Metrics.badgeSize, height: Metrics.badgeSize)
            .background(fill, in: Circle())
            .padding(Metrics.badgeInset)
    }

    private func pill(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 5, content: content)
            .font(.caption2)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.black.opacity(0.55), in: Capsule())
            .padding(Metrics.badgeInset)
    }
}

// MARK: - Context menu

/// What a click with the secondary button offers for videos. A click on an
/// unselected item acts on that item; a click inside the selection acts on all of it.
struct LibraryItemMenu: View {
    private let explicit: Set<String>?
    private let clicked: String?

    @Environment(LibraryStore.self) private var store

    init(ids: Set<String>) {
        explicit = ids
        clicked = nil
    }

    init(clicked: String) {
        explicit = nil
        self.clicked = clicked
    }

    private var ids: Set<String> {
        if let explicit {
            return explicit
        }
        guard let clicked else { return [] }
        let selection = store.videoSelection
        return selection.contains(clicked) ? selection : [clicked]
    }

    var body: some View {
        let ids = ids
        if !ids.isEmpty {
            videoItems(ids)
        }
    }

    @ViewBuilder
    private func videoItems(_ ids: Set<String>) -> some View {
        Button("Quick Look") { store.toggleQuickLook(ids.first) }
        Button("Open Wallpaper Settings…") { store.openWallpaperSettings() }
        if let pair = store.pairAction(for: ids) {
            VideoPairActionButtons(pair: pair, store: store)
        }
        Divider()
        Menu("Add to Collection") {
            ForEach(store.collections) { collection in
                Button(collection.name) { store.addVideos(ids, toCollection: collection.id) }
            }
            if !store.collections.isEmpty {
                Divider()
            }
            Button("New Collection") { store.newCollection(with: ids) }
        }
        if case .collection = store.section {
            Button("Remove from Collection") { store.removeFromCollection(ids) }
        }
        Divider()
        Button("Show in Finder") { store.showInFinder(ids) }
        Divider()
        let title: LocalizedStringKey = if ids.count == 1, let id = ids.first, store.pairs[id] != nil {
            "Delete Pair…"
        } else {
            ids.count == 1 ? "Delete…" : "Delete \(ids.count) Videos…"
        }
        Button(title, role: .destructive) {
            store.requestDelete(ids)
        }
    }
}
