import AppKit
import Foundation

/// A place in the library window's sidebar.
enum LibrarySection: Hashable, RawRepresentable {
    /// The defaults key the library window keeps its section in; set it before
    /// opening the window to open at that section.
    static let storageKey = "librarySection"

    case allVideos
    case lightDarkPairs
    case inUse
    /// One of the user's collections, by ``VideoCollection/id``.
    case collection(String)

    init?(rawValue: String) {
        switch rawValue {
        case "all": self = .allVideos
        case "lightDarkPairs": self = .lightDarkPairs
        case "inUse": self = .inUse
        default:
            if rawValue.hasPrefix("collection:") {
                self = .collection(String(rawValue.dropFirst("collection:".count)))
            } else {
                return nil
            }
        }
    }

    var rawValue: String {
        switch self {
        case .allVideos: "all"
        case .lightDarkPairs: "lightDarkPairs"
        case .inUse: "inUse"
        case let .collection(id): "collection:\(id)"
        }
    }
}

enum LibraryViewMode: String {
    case icons
    case list
}

/// Icon sizes for the grid, the width of one thumbnail in points. A thumbnail is drawn
/// at exactly this width, so the largest size stays within the 640-pixel thumbnails the
/// library keeps (320 points at 2x).
enum LibraryIconSize {
    static let range: ClosedRange<Double> = 120 ... 320
    static let standard: Double = 180
    static let step: Double = 40

    static func clamped(_ size: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, size))
    }
}

/// One library video, flattened for sorting in a table.
nonisolated struct VideoRow: Identifiable, Sendable {
    let entry: VideoDeploymentService.EntryInfo
    let isInUse: Bool
    let isPair: Bool
    let fileSize: Int64

    var id: String {
        entry.id
    }

    var name: String {
        entry.name
    }

    var pixelCount: Int {
        Int(entry.resolution.width * entry.resolution.height)
    }

    var fps: Double {
        entry.fps
    }

    var duration: Double {
        entry.duration
    }

    var dateAdded: Date {
        entry.dateAdded
    }

    var resolutionLabel: String {
        switch (Int(entry.resolution.width), Int(entry.resolution.height)) {
        case (0, _): "—"
        case (3_840, 2_160): "4K"
        case (2_560, 1_440): "1440p"
        case (1_920, 1_080): "1080p"
        case let (width, height): "\(width) × \(height)"
        }
    }
}

/// What one grid tile draws.
nonisolated struct LibraryTileModel: Identifiable, Equatable {
    enum Badge: Equatable {
        case inUse
        /// Work on the item, with its completed fraction.
        case working(label: String, progress: Double)
    }

    let id: String
    let title: String
    let image: URL?
    /// The file a tile plays while the pointer rests on it.
    let video: URL?
    let placeholderSymbol: String
    let badge: Badge?
    let help: String
    var isPair = false
}

/// Finder's click rules for a grid: a click selects one item, ⌘-click toggles one,
/// ⇧-click extends from the last clicked item.
enum GridSelection {
    static func click(
        _ id: String, in ordered: [String], selection: inout Set<String>, anchor: inout String?,
    ) {
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.command) {
            if selection.contains(id) {
                selection.remove(id)
            } else {
                selection.insert(id)
            }
            anchor = id
        } else if modifiers.contains(.shift), let anchor,
                  let start = ordered.firstIndex(of: anchor), let end = ordered.firstIndex(of: id) {
            selection.formUnion(ordered[min(start, end) ... max(start, end)])
        } else {
            selection = [id]
            anchor = id
        }
    }
}

/// Keep the warning and the deletion bound to the same selection even if the library refreshes.
struct LibraryDeletion {
    let entries: [VideoDeploymentService.EntryInfo]
    let pairs: [String: VideoPairSelection]

    var isSinglePair: Bool {
        entries.count == 1 && !pairs.isEmpty
    }

    var title: String {
        if entries.count == 1, let entry = entries.first {
            return isSinglePair ? String(localized: "Delete the pair “\(entry.name)”?") : String(localized: "Delete “\(entry.name)”?")
        }
        return pairs.isEmpty ? String(localized: "Delete \(entries.count) Videos?") : String(localized: "Delete \(entries.count) Library Items?")
    }

    var message: String {
        guard !pairs.isEmpty else { return String(localized: "The \(entries.count) videos leave your library and System Settings.") }
        let warning = isSinglePair
            ? String(localized: "This removes the pair from your library and System Settings and permanently deletes both library copies.")
            : String(localized: "The selected items will be removed from your library and System Settings. Both library copies of each pair below will be permanently deleted.")
        let names = entries.compactMap { entry -> String? in
            guard let selection = pairs[entry.id], let pair = selection.saved else { return nil }
            let light = selection.entry(light: true, swapped: pair.swapped)?.name ?? (pair.swapped ? pair.validation.alternate : pair.validation.original).basename
            let dark = selection.entry(light: false, swapped: pair.swapped)?.name ?? (pair.swapped ? pair.validation.original : pair.validation.alternate).basename
            return String(localized: "Light — \(light)\nDark — \(dark)")
        }
        return ([warning] + names).joined(separator: "\n\n")
    }
}
