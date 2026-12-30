import AppKit
import os
import SwiftUI

/// The library window's state and intents: the place shown and how, what is selected,
/// and what the user asked to do with it.
@Observable
final class LibraryStore {
    @ObservationIgnored private unowned let manager: LiderallyManager

    private enum Key {
        static let viewMode = "libraryViewMode"
        static let iconSize = "libraryIconSize"
    }

    // MARK: - What is shown

    var section: LibrarySection {
        didSet {
            guard section != oldValue else { return }
            UserDefaults.standard.set(section.rawValue, forKey: LibrarySection.storageKey)
            search = ""
            videoSelection = []
            anchor = nil
        }
    }

    var viewMode: LibraryViewMode {
        didSet {
            guard viewMode != oldValue else { return }
            UserDefaults.standard.set(viewMode.rawValue, forKey: Key.viewMode)
        }
    }

    /// The width of one grid thumbnail, in points.
    var iconSize: Double {
        didSet {
            guard iconSize != oldValue else { return }
            UserDefaults.standard.set(iconSize, forKey: Key.iconSize)
        }
    }

    /// The sidebar's selection: a row is always selected, so clearing it changes nothing.
    var sidebarSelection: LibrarySection? {
        get { section }
        set {
            if let newValue {
                section = newValue
            }
        }
    }

    var search = ""
    var showInspector = true
    private(set) var columnVisibility = NavigationSplitViewVisibility.all

    var showsSidebar: Bool {
        columnVisibility != .detailOnly
    }
    var videoSort = [KeyPathComparator(\VideoRow.dateAdded, order: .reverse)]

    // MARK: - Selection and requests

    var videoSelection: Set<String> = []
    var pairSheet: VideoPairSelection?
    var libraryError: String?
    /// The videos a delete confirmation is asking about.
    var pendingDelete: LibraryDeletion?

    var isConfirmingDelete: Bool {
        get { pendingDelete != nil }
        set {
            if !newValue {
                pendingDelete = nil
            }
        }
    }

    /// The file Quick Look is showing.
    var quickLookURL: URL?
    private(set) var quickLookURLs: [URL] = []

    /// Bumped on every library reload; thumbnails reload when it changes.
    private(set) var revision = 0
    private var entries: [VideoDeploymentService.EntryInfo] = []
    private var sourceEntries: [VideoDeploymentService.EntryInfo] = []
    private(set) var pairs: [String: VideoPairSelection] = [:]
    /// The user's collections, in sidebar order.
    private(set) var collections: [VideoCollection] = []
    /// The collection whose name the sidebar is editing in place.
    var editingCollection: String?
    /// The collection a drag of videos is over, which the sidebar shows selected.
    var collectionDropTarget: String?
    /// A collection the user asked to delete.
    var deletingCollection: VideoCollection?
    /// The latest collection save, which each new save waits for.
    @ObservationIgnored private var collectionSave: Task<Void, Never>?
    @ObservationIgnored private var fileSizes: [String: Int64] = [:]
    @ObservationIgnored private var anchor: String?

    init(manager: LiderallyManager) {
        self.manager = manager
        let defaults = UserDefaults.standard
        section = defaults.string(forKey: LibrarySection.storageKey).flatMap(LibrarySection.init(rawValue:)) ?? .allVideos
        viewMode = defaults.string(forKey: Key.viewMode).flatMap(LibraryViewMode.init(rawValue:)) ?? .icons
        let storedSize = defaults.double(forKey: Key.iconSize)
        iconSize = storedSize > 0 ? LibraryIconSize.clamped(storedSize) : LibraryIconSize.standard
    }

    // MARK: - Rows

    private var inUseIDs: Set<String> {
        Set(manager.prefsService.selections.map { visibleVideoID(for: $0.videoID) })
    }

    /// The videos of the current section that match the search, in sort order.
    var videoRows: [VideoRow] {
        let inUse = inUseIDs
        let collected: Set<String>? = if case let .collection(id) = section {
            Set(collections.first { $0.id == id }.map(members(of:)) ?? [])
        } else {
            nil
        }
        return entries.compactMap { entry -> VideoRow? in
            let pair = pairs[entry.id]
            let isInUse = inUse.contains(entry.id)
            if section == .inUse, !isInUse {
                return nil
            }
            if let collected, !collected.contains(entry.id) {
                return nil
            }
            if section == .lightDarkPairs, pair == nil {
                return nil
            }
            let members = pair?.members ?? [entry]
            guard search.isEmpty || entry.name.localizedStandardContains(search)
                || members.contains(where: { $0.name.localizedStandardContains(search) }) else { return nil }
            let size = members.reduce(0) { $0 + (fileSizes[$1.id] ?? 0) }
            return VideoRow(entry: entry, isInUse: isInUse, isPair: pair != nil, fileSize: size)
        }
        .sorted(using: videoSort)
    }

    struct Counts: Equatable {
        var all = 0
        var inUse = 0
        var pairs = 0
        var collections: [String: Int] = [:]
    }

    var counts: Counts {
        let inUse = inUseIDs
        return Counts(
            all: entries.count,
            inUse: entries.count { inUse.contains($0.id) },
            pairs: pairs.count,
            collections: Dictionary(uniqueKeysWithValues: collections.map { ($0.id, members(of: $0).count) }),
        )
    }

    var selectedVideos: [VideoDeploymentService.EntryInfo] {
        entries.filter { videoSelection.contains($0.id) }
    }

    /// The size of a library video's file, as read at the last reload.
    func fileSize(ofVideo entryID: String) -> Int64? {
        fileSizes[entryID]
    }

    var hasSelection: Bool {
        !videoSelection.isEmpty
    }

    // MARK: - Loading

    /// Read the library from disk. Thumbnails are decoded again: a replaced video keeps
    /// its thumbnail's file name.
    func reload() {
        let directory = VideoDeploymentService.videosFolderURL
        let initialRecords = (try? AppearancePair.read(in: directory)) ?? []
        let pending = initialRecords.filter { $0.deletionPending == true }
        for record in pending {
            do {
                try record.finishDeletion(in: directory)
            } catch {
                Log.video.error("Could not finish deleting pair \(record.owner): \(error.localizedDescription)")
            }
        }
        let records = pending.isEmpty ? initialRecords : (try? AppearancePair.read(in: directory)) ?? initialRecords
        let physical = VideoDeploymentService.listEntries()
        sourceEntries = physical
        fileSizes = Dictionary(uniqueKeysWithValues: physical.map { entry in
            (entry.id, VideoDeploymentService.fileSize(for: entry) ?? 0)
        })
        let byID = Dictionary(uniqueKeysWithValues: physical.map { ($0.id, $0) })
        var groups: [String: VideoPairSelection] = [:]
        var hidden: Set<String> = []
        for record in records {
            let first = byID[record.owner]
            let second = byID[record.counterpart]
            guard let visible = first ?? second else { continue }
            groups[visible.id] = VideoPairSelection(first: first, second: second, saved: record)
            if first != nil {
                hidden.insert(record.counterpart)
            }
        }
        pairs = groups
        entries = physical.compactMap { source in
            guard !hidden.contains(source.id) else { return nil }
            var entry = source
            entry.name = groups[entry.id]?.saved?.name ?? entry.name
            return entry
        }
        // A save still on its way would put back what it is changing.
        if collectionSave == nil {
            collections = VideoCollection.read(in: directory)
        }
        if case let .collection(id) = section, !collections.contains(where: { $0.id == id }) {
            section = .allVideos
        }
        if let editing = editingCollection, !collections.contains(where: { $0.id == editing }) {
            editingCollection = nil
        }
        let known = Set(entries.map(\.id))
        videoSelection = Set(videoSelection.map(visibleVideoID(for:))).intersection(known)
        anchor = anchor.map(visibleVideoID(for:))

        ThumbnailCache.removeAll()
        revision += 1
    }

    /// The library videos in `collection`, by the IDs the browser shows them under.
    func members(of collection: VideoCollection) -> [String] {
        collection.choices(among: Set(entries.map(\.id)), pairs: pairs.values.compactMap(\.saved))
    }

    /// The thumbnail of a collection's first video, or of a pair's light video.
    func coverURL(of collection: VideoCollection) -> URL? {
        guard let first = members(of: collection).first else { return nil }
        let pair = pairs[first]
        let id = pair?.entry(light: true, swapped: pair?.saved?.swapped == true)?.id ?? first
        return VideoDeploymentService.thumbnailURL(for: id)
    }

    private func visibleVideoID(for id: String) -> String {
        pairs.first { $0.value.saved?.contains(id) == true }?.key ?? id
    }

    /// Show one video selected in All Videos.
    func reveal(videoID: String) {
        let visible = visibleVideoID(for: videoID)
        guard entries.contains(where: { $0.id == visible }) else { return }
        section = .allVideos
        videoSelection = [visible]
    }

    // MARK: - Selection

    private var orderedIDs: [String] {
        videoRows.map(\.id)
    }

    /// A click on a grid tile, with Finder's modifier rules.
    func click(_ id: String) {
        var current = videoSelection
        GridSelection.click(id, in: orderedIDs, selection: &current, anchor: &anchor)
        videoSelection = current
    }

    func clearSelection() {
        guard hasSelection else { return }
        videoSelection = []
    }

    /// Move a grid's selection one tile in `direction`, `columns` tiles per row. Returns the
    /// tile now selected.
    @discardableResult
    func moveSelection(_ direction: MoveCommandDirection, columns: Int) -> String? {
        let ordered = orderedIDs
        guard !ordered.isEmpty else { return nil }
        let from = anchor.flatMap(ordered.firstIndex(of:)) ?? ordered.firstIndex(where: videoSelection.contains)
        guard let from else {
            videoSelection = [ordered[0]]
            anchor = ordered[0]
            return ordered[0]
        }
        let step = switch direction {
        case .left: -1
        case .right: 1
        case .up: -columns
        case .down: columns
        @unknown default: 0
        }
        let target = from + step
        guard ordered.indices.contains(target) else { return ordered[from] }
        videoSelection = [ordered[target]]
        anchor = ordered[target]
        return ordered[target]
    }

    // MARK: - Quick Look

    /// Show `id`, or the first selected item, in Quick Look; a second call closes it.
    func toggleQuickLook(_ id: String? = nil) {
        guard quickLookURL == nil else {
            quickLookURL = nil
            return
        }
        let target = id.flatMap { id in entries.first { $0.id == id } }
            ?? videoRows.first { videoSelection.contains($0.id) }?.entry
        guard let entry = target else { return }
        if let pair = pairs[entry.id], let saved = pair.saved {
            quickLookURLs = [
                pair.entry(light: true, swapped: saved.swapped),
                pair.entry(light: false, swapped: saved.swapped),
            ].compactMap(\.self).map(VideoDeploymentService.videoURL(for:))
        } else {
            quickLookURLs = [VideoDeploymentService.videoURL(for: entry)]
        }
        quickLookURL = quickLookURLs.first
    }

    // MARK: - Intents

    func addVideo() {
        manager.openVideoChooser()
    }

    func importVideos(_ urls: [URL]) {
        Task(name: "Import dropped videos") {
            for url in urls {
                await manager.importVideo(url)
            }
        }
    }

    func showInFinder(_ ids: Set<String>) {
        let urls = entries.filter { ids.contains($0.id) }.flatMap { entry in
            (pairs[entry.id]?.members ?? [entry]).map(VideoDeploymentService.videoURL(for:))
        }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func showSelectionInFinder() {
        showInFinder(videoSelection)
    }

    func pairAction(for ids: Set<String>) -> VideoPairSelection? {
        if ids.count == 1, let id = ids.first, let pair = pairs[id],
           pair.saved?.deletionPending != true, !isEditingBlocked(pair) {
            return pair
        }
        guard ids.count == 2 else { return nil }
        let selected = entries.filter { ids.contains($0.id) }
        guard selected.count == 2, selected.allSatisfy({ pairs[$0.id] == nil }) else { return nil }
        let pair = VideoPairSelection(first: selected[0], second: selected[1], saved: nil)
        return isEditingBlocked(pair) ? nil : pair
    }

    private func isEditingBlocked(_ pair: VideoPairSelection) -> Bool {
        guard let working = manager.optimizingEntryID else { return false }
        return pair.id == working || pair.members.contains { $0.id == working }
    }

    func completePairEdit(_ ids: Set<String>) {
        reload()
        if section == .lightDarkPairs {
            section = .allVideos
        }
        videoSelection = ids.intersection(videoRows.map(\.id))
    }

    func swapAppearances(_ pair: VideoPairSelection) {
        guard let record = pair.saved, pair.members.count == 2, !isEditingBlocked(pair) else { return }
        do {
            try record.edit(in: VideoDeploymentService.videosFolderURL, split: false)
            VideoDeploymentService.notifyExtensionLibraryChanged()
        } catch {
            libraryError = error.localizedDescription
        }
    }

    func removeMemberVariants(_ removal: AppearancePair.MemberVariantRemoval) {
        Task {
            do {
                try await removal.remove(in: VideoDeploymentService.videosFolderURL)
                VideoDeploymentService.notifyExtensionLibraryChanged()
            } catch {
                libraryError = error.localizedDescription
                reload()
            }
        }
    }

    func renameVideo(entryID: String, to name: String) {
        do {
            if let pair = pairs[entryID]?.saved {
                try pair.rename(to: name, in: VideoDeploymentService.videosFolderURL)
                VideoDeploymentService.notifyExtensionLibraryChanged()
            } else {
                try VideoDeploymentService.renameEntry(entryID: entryID, to: name)
            }
        } catch {
            libraryError = error.localizedDescription
        }
    }

    /// Ask to delete `ids`, or the selected videos.
    func requestDelete(_ ids: Set<String>? = nil) {
        let ids = ids ?? videoSelection
        let selected = entries.filter { ids.contains($0.id) }
        guard !selected.isEmpty else { return }
        pendingDelete = LibraryDeletion(entries: selected, pairs: pairs.filter { ids.contains($0.key) })
    }

    func confirmDelete() {
        guard let deletion = pendingDelete else { return }
        pendingDelete = nil
        var failures: [String] = []
        for entry in deletion.entries {
            do {
                if let record = deletion.pairs[entry.id]?.saved {
                    try VideoDeploymentService.removePair(record)
                } else {
                    try VideoDeploymentService.removeVideo(entryID: entry.id)
                }
                videoSelection.remove(entry.id)
            } catch {
                failures.append("\(entry.name) — \(error.localizedDescription)")
            }
        }
        reload()
        if !failures.isEmpty {
            libraryError = failures.joined(separator: "\n")
        }
    }

    /// Show or hide the inspector.
    func toggleInspector() {
        let opens = !showInspector
        change(opening: opens, needs: LibraryLayout.windowMinWidth(sidebar: showsSidebar, inspector: true)) {
            showInspector.toggle()
        }
    }

    /// Show or hide the sidebar, as the split view asks.
    func setColumnVisibility(_ visibility: NavigationSplitViewVisibility) {
        let opens = visibility != .detailOnly && !showsSidebar
        change(opening: opens, needs: LibraryLayout.windowMinWidth(sidebar: true, inspector: showInspector)) {
            columnVisibility = visibility
        }
    }

    /// Show or hide a column. A window narrower than `width` is too narrow for a column
    /// that opens, so it widens first; a window that cannot widen keeps the column shut.
    /// A column that opens in too narrow a window is pushed aside by AppKit with the whole
    /// split view, or ends its layout in an exception.
    private func change(opening: Bool, needs width: CGFloat, _ body: () -> Void) {
        guard !opening || makeRoom(width) else { return }
        body()
    }

    /// Widen the library window to `width`, moving it left where the screen ends. False
    /// when the window stays narrower, as in full screen beside another app.
    private func makeRoom(_ width: CGFloat) -> Bool {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == LibraryLayout.windowID }) else {
            return true
        }
        var frame = window.frame
        guard frame.width < width else { return true }
        frame.size.width = width
        if let visible = window.screen?.visibleFrame {
            frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - width))
        }
        window.setFrame(frame, display: true)
        return window.frame.width >= width
    }

    func stepIconSize(by steps: Double) {
        iconSize = LibraryIconSize.clamped(iconSize + steps * LibraryIconSize.step)
    }

    // MARK: - Collections

    /// Make an untitled collection holding `ids` and start editing its name.
    func newCollection(with ids: Set<String> = []) {
        let members = videoRows.map(\.id).filter(ids.contains)
        let collection = VideoCollection(name: untitledCollectionName(), members: members)
        changeCollections { $0.insert(collection, at: 0) }
        section = .collection(collection.id)
        editingCollection = collection.id
    }

    /// Finish editing a collection's name. An empty name keeps the one it had.
    func renameCollection(_ id: String, to name: String) {
        editingCollection = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, collections.first(where: { $0.id == id })?.name != trimmed else { return }
        changeCollections { collections in
            guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
            collections[index].name = trimmed
        }
    }

    func deleteCollection(_ id: String) {
        changeCollections { $0.removeAll { $0.id == id } }
    }

    func addVideos(_ ids: Set<String>, toCollection id: String) {
        let ordered = videoRows.map(\.id).filter(ids.contains)
        changeCollections { $0.add(ordered.isEmpty ? Array(ids) : ordered, to: id) }
    }

    /// Take `ids`, or the selected videos, out of the collection shown.
    func removeFromCollection(_ ids: Set<String>? = nil) {
        guard case let .collection(id) = section else { return }
        let ids = ids ?? videoSelection
        // A pair can be in a collection under either member's ID.
        let expanded = ids.union(ids.flatMap { pairs[$0]?.members.map(\.id) ?? [] })
        changeCollections { $0.remove(expanded, from: id) }
        videoSelection.subtract(ids)
    }

    /// "Untitled Collection", numbered past the ones that already exist.
    private func untitledCollectionName() -> String {
        let base = String(localized: "Untitled Collection")
        let names = Set(collections.map(\.name))
        guard names.contains(base) else { return base }
        let number = (2...).first { !names.contains("\(base) \($0)") }!
        return "\(base) \(number)"
    }

    /// Show a change at once and save it off the main actor, after the saves before it:
    /// the library lock can be held by the extension's scan. A failed save shows its error
    /// and puts back what is on disk.
    private func changeCollections(_ change: @escaping @Sendable (inout [VideoCollection]) -> Void) {
        change(&collections)
        collections = VideoCollection.sanitized(collections)
        let directory = VideoDeploymentService.videosFolderURL
        let previous = collectionSave
        let save = Task {
            await previous?.value
            do {
                try await Self.saveCollections(change, in: directory)
                VideoDeploymentService.notifyExtensionLibraryChanged()
            } catch {
                libraryError = error.localizedDescription
                collections = VideoCollection.read(in: directory)
            }
        }
        collectionSave = save
        Task {
            await save.value
            if collectionSave == save {
                collectionSave = nil
            }
        }
    }

    @concurrent
    private nonisolated static func saveCollections(
        _ change: @Sendable (inout [VideoCollection]) -> Void, in directory: URL,
    ) async throws {
        try VideoCollection.update(in: directory, change)
    }

    func openWallpaperSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")!)
    }
}
