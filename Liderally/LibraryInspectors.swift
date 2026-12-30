import AVFoundation
import SwiftUI
import VideoToolbox

/// The inspector column: what is selected in the current section.
struct LibraryInspector: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        let selected = store.selectedVideos
        if selected.count == 1, let entry = selected.first {
            VideoInspector(entry: entry)
                .id(entry.id)
        } else if selected.count == 2, let pair = store.pairAction(for: store.videoSelection) {
            ScrollView {
                VStack(alignment: .leading, spacing: InspectorMetrics.sectionSpacing) {
                    PairComparisonView(selection: pair, swapped: false, contentMode: .fill)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: InspectorMetrics.previewRadius))
                    PairMemberNames(pair: pair, swapped: false)
                    InspectorSection(title: "Paired Wallpaper Actions") {
                        VideoPairActionButtons(pair: pair, store: store)
                    }
                }
                .inspectorPadding()
            }
        } else if selected.count > 1 {
            SelectionSummary(count: selected.count)
        } else {
            emptySelection(Text("Select a video to view its details."))
        }
    }

    private func emptySelection(_ description: Text) -> some View {
        ContentUnavailableView {
            Label("No Selection", systemImage: "sidebar.right")
        } description: {
            description
        }
    }
}

/// The inspector when several things are selected.
private struct SelectionSummary: View {
    let count: Int

    var body: some View {
        ContentUnavailableView {
            Label("\(count) Selected", systemImage: "square.stack")
        }
    }
}

// MARK: - Shared pieces

private enum InspectorMetrics {
    static let padding: CGFloat = 16
    static let sectionSpacing: CGFloat = 16
    static let previewRadius: CGFloat = 8
}

private extension View {
    /// The inspector's content padding. Its top inset is the grid's, so the preview lines
    /// up with the first row of tiles.
    func inspectorPadding() -> some View {
        padding(.horizontal, InspectorMetrics.padding)
            .padding(.bottom, InspectorMetrics.padding)
            .padding(.top, LibraryGridMetrics.padding)
    }
}

/// A titled group of inspector content.
private struct InspectorSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One fact: its name and its value.
private struct InfoRow: Identifiable {
    let label: String
    let value: String

    var id: String {
        label
    }
}

/// Facts as label and value rows, divided like Finder's preview pane.
private struct InfoRows: View {
    let rows: [InfoRow]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: row.label)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Text(verbatim: row.value)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 5)
                .overlay(alignment: .top) {
                    if row.id != rows.first?.id {
                        Divider()
                    }
                }
            }
        }
        .font(.callout)
    }
}

// MARK: - Video

private struct PairMemberNames: View {
    let pair: VideoPairSelection
    let swapped: Bool

    var body: some View {
        let light = pair.entry(light: true, swapped: swapped)?.name ?? String(localized: "File unavailable")
        let dark = pair.entry(light: false, swapped: swapped)?.name ?? String(localized: "File unavailable")
        VStack(alignment: .leading, spacing: 3) {
            Label(light, systemImage: "sun.max")
                .accessibilityLabel(Text("Light — \(light)"))
            Label(dark, systemImage: "moon")
                .accessibilityLabel(Text("Dark — \(dark)"))
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// The video track's codec, and whether this Mac decodes it in hardware.
nonisolated struct VideoCodec: Equatable {
    let label: String
    let isHardwareDecoded: Bool

    static func load(from url: URL) async -> VideoCodec? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let description = try? await track.load(.formatDescriptions).first
        else { return nil }
        let code = CMFormatDescriptionGetMediaSubType(description)
        let label = switch code {
        case kCMVideoCodecType_HEVC: "HEVC"
        case kCMVideoCodecType_H264: "H.264"
        case kCMVideoCodecType_VP9: "VP9"
        case kCMVideoCodecType_AV1: "AV1"
        default: fourCharacterCode(code)
        }
        return VideoCodec(label: label, isHardwareDecoded: VTIsHardwareDecodeSupported(code))
    }

    private static func fourCharacterCode(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "—"
    }
}

/// One library video: it plays, then its name, where it is in use, and its facts.
struct VideoInspector: View {
    let entry: VideoDeploymentService.EntryInfo

    @Environment(LiderallyManager.self) private var manager
    @Environment(LibraryStore.self) private var store
    @State private var codec: VideoCodec?
    @State private var fileSize: Int64?
    @State private var confirmingRemoveVariants = false
    @State private var memberRequest: Task<Void, Never>?
    @State private var memberVariantRemoval: AppearancePair.MemberVariantRemoval?
    @State private var sdrTargetID: String?

    private var pair: VideoPairSelection? {
        store.pairs[entry.id]
    }

    private var target: VideoOptimizationTarget {
        VideoOptimizationTarget(entry: entry, pair: pair)
    }

    private var isWorkingOnThis: Bool {
        manager.isOptimizing && manager.optimizingEntryID == target.id
    }

    private var isConvertingThis: Bool {
        isWorkingOnThis && manager.isConverting
    }

    /// What the file facts depend on: the entry, its file, and whether a conversion of it
    /// is running, so they reload once a conversion swaps the file.
    private struct FileKey: Equatable {
        let entryID: String
        let filename: String
        let isConverting: Bool
        let revision: Int
    }

    private var usedOn: [String] {
        manager.prefsService.selections.filter {
            $0.videoID == entry.id || pair?.saved?.contains($0.videoID) == true
        }.map { selection in
            if let spaceName = selection.spaceName {
                "\(selection.displayName) · \(spaceName)"
            } else {
                selection.displayName
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: InspectorMetrics.sectionSpacing) {
                if let pair, let record = pair.saved {
                    PairComparisonView(selection: pair, swapped: record.swapped, contentMode: .fill)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: InspectorMetrics.previewRadius))
                        .id(store.revision)
                } else {
                    VideoPreview(
                        url: VideoDeploymentService.videoURL(for: entry),
                        poster: VideoDeploymentService.thumbnailURL(for: entry.id),
                        revision: store.revision,
                    )
                }
                header
                if let codec, !codec.isHardwareDecoded {
                    softwareDecodeNotice(codec.label)
                }
                InfoRows(rows: facts)
                if let editablePair = store.pairAction(for: [entry.id]) {
                    InspectorSection(title: "Paired Wallpaper Actions") {
                        VideoPairActionButtons(pair: editablePair, store: store)
                    }
                }
                InspectorSection(title: "Optimization") {
                    optimization
                    memberVariantMenu
                }
            }
            .inspectorPadding()
        }
        .alert("Remove Variants", isPresented: $confirmingRemoveVariants) {
            Button("Remove", role: .destructive) {
                if let removal = memberVariantRemoval {
                    store.removeMemberVariants(removal)
                    memberVariantRemoval = nil
                } else {
                    manager.removeVariants(for: target)
                }
            }
            Button("Cancel", role: .cancel) { memberVariantRemoval = nil }
        } message: {
            if let removal = memberVariantRemoval {
                Text("Removes \(removal.filenames.formatted(.list(type: .and))). The original videos and paired variants are kept.")
            } else if pair != nil {
                Text("This will remove the optimized versions of both videos and keep the original pair.")
            } else {
                let rates = target.storedTiers.map { String(localized: "\($0.fps) fps") }
                Text("Deletes the \(rates.formatted(.list(type: .and))) copies.")
            }
        }
        .task(id: FileKey(
            entryID: entry.id, filename: entry.filename, isConverting: isConvertingThis, revision: store.revision,
        )) {
            let url = VideoDeploymentService.videoURL(for: entry)
            fileSize = VideoDeploymentService.fileSize(for: entry)
            let loaded = await VideoCodec.load(from: url)
            guard !Task.isCancelled else { return }
            codec = loaded
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                InspectorNameField(entryID: entry.id, name: entry.name)
                    .id(entry.id)
                if let pair, let record = pair.saved {
                    PairMemberNames(pair: pair, swapped: record.swapped)
                }
                let usedOn = usedOn
                if !usedOn.isEmpty {
                    Label {
                        Text("In use on \(usedOn.joined(separator: ", "))")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                    }
                    .font(.callout)
                }
            }
            Button("Open Wallpaper Settings…") { store.openWallpaperSettings() }
                .help("Liderally wallpapers are selected in System Settings → Wallpaper")
        }
    }

    // MARK: Facts

    private var facts: [InfoRow] {
        var rows: [InfoRow] = []
        if entry.resolution != .zero {
            let size = "\(Int(entry.resolution.width)) × \(Int(entry.resolution.height))"
            rows.append(InfoRow(label: String(localized: "Resolution"), value: size))
        }
        if entry.fps > 0 {
            rows.append(InfoRow(label: String(localized: "Frame Rate"), value: String(localized: "\(Int(entry.fps.rounded())) fps")))
        }
        if entry.duration > 0 {
            let duration = Duration.seconds(entry.duration).formatted(.time(pattern: .minuteSecond))
            rows.append(InfoRow(label: String(localized: "Duration"), value: duration))
        }
        let totalSize = pair?.members.reduce(0) { $0 + (store.fileSize(ofVideo: $1.id) ?? 0) } ?? fileSize
        if let totalSize {
            let size = ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
            rows.append(InfoRow(label: String(localized: "Size"), value: size))
        }
        if let sourceIsHDR = entry.sourceIsHDR {
            let range = sourceIsHDR ? String(localized: "HDR") : String(localized: "SDR")
            rows.append(InfoRow(label: String(localized: "Dynamic Range"), value: range))
        }
        if let codec {
            rows.append(InfoRow(label: String(localized: "Codec"), value: codec.label))
        }
        let added = entry.dateAdded.formatted(date: .abbreviated, time: .omitted)
        rows.append(InfoRow(label: String(localized: "Added"), value: added))
        return rows
    }

    // MARK: Software decoding

    private func softwareDecodeNotice(_ codecLabel: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("This Mac decodes \(codecLabel) in software, so playback can stutter.")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
            }
            .font(.callout)

            if isConvertingThis {
                ProgressView(value: manager.optimizationProgress) {
                    Text("Converting…")
                        .font(.callout)
                }
                Button("Cancel") { manager.cancelOptimization() }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else if pair == nil {
                Button {
                    manager.convertToHEVC(entryID: entry.id)
                } label: {
                    Text("Convert to HEVC")
                        .frame(maxWidth: .infinity)
                }
                .disabled(manager.isOptimizing)
            }
        }
    }

    // MARK: Optimization

    @ViewBuilder
    private var memberVariantMenu: some View {
        if let pair = store.pairAction(for: [entry.id]), let record = pair.saved,
           pair.members.contains(where: { $0.variants?.contains(where: \.hasGeneratedFilename) == true }) {
            Menu("Remove Single-Video Variants…") {
                ForEach([true, false], id: \.self) { light in
                    if let member = pair.entry(light: light, swapped: record.swapped),
                       member.variants?.contains(where: \.hasGeneratedFilename) == true {
                        Button {
                            memberRequest?.cancel()
                            memberRequest = Task {
                                var isCurrent: Bool {
                                    !Task.isCancelled && store.pairAction(for: store.videoSelection)?.saved == record
                                }
                                do {
                                    let removal = try await record.memberVariantRemoval(for: member.id, in: VideoDeploymentService.videosFolderURL)
                                    guard isCurrent else { return }
                                    memberVariantRemoval = removal
                                    confirmingRemoveVariants = true
                                } catch {
                                    if isCurrent {
                                        store.libraryError = error.localizedDescription
                                    }
                                }
                            }
                        } label: {
                            let title = member.name
                            Label {
                                light ? Text("Light — \(title)") : Text("Dark — \(title)")
                            } icon: {
                                Image(systemName: light ? "sun.max" : "moon")
                            }
                        }
                    }
                }
            }
            .fixedSize()
            .onDisappear { memberRequest?.cancel() }
        }
    }

    @ViewBuilder
    private var optimization: some View {
        if isWorkingOnThis, !manager.isConverting {
            ProgressView(value: manager.optimizationProgress) {
                Text("Optimizing…")
                    .font(.callout)
            }
            Button("Cancel") { manager.cancelOptimization() }
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            let target = target
            let variants = target.tiers
            let storedTiers = target.storedTiers
            if variants.isEmpty {
                optimizationMenu(for: target, regenerating: !storedTiers.isEmpty)
            } else {
                if entry.sourceIsHDR == true {
                    Text(target.convertedToSDR ? "Optimized · SDR" : "Optimized · HDR")
                        .font(.callout)
                }
                InfoRows(rows: variants.map { variant in
                    InfoRow(
                        label: String(localized: "\(variant.fps) fps"),
                        value: "\(Int(variant.resolution.width)) × \(Int(variant.resolution.height))",
                    )
                })
            }
            if !storedTiers.isEmpty {
                Button("Remove Variants") {
                    memberRequest?.cancel()
                    memberVariantRemoval = nil
                    confirmingRemoveVariants = true
                }
            }
        }
    }

    @ViewBuilder
    private func optimizationMenu(for target: VideoOptimizationTarget, regenerating: Bool) -> some View {
        let unavailable = target.eligibilityError
        Menu {
            if entry.sourceIsHDR == true {
                Toggle("Convert to SDR", isOn: Binding(
                    get: { sdrTargetID == target.id },
                    set: { sdrTargetID = $0 ? target.id : nil },
                ))
                Divider()
            }
            ForEach(OptimizationPreset.allCases) { preset in
                Button {
                    manager.optimize(target, preset: preset, convertToSDR: sdrTargetID == target.id)
                } label: {
                    Text(preset.title)
                    Text(preset.description)
                }
            }
        } label: {
            if regenerating {
                Text("Regenerate Variants")
            } else {
                Text("Create Variants")
            }
        }
        .fixedSize()
        .disabled(unavailable != nil || manager.isOptimizing)
        if let unavailable {
            Text(unavailable.localizedDescription)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// The selected video, playing muted on a loop over its poster frame. A click opens it
/// in Quick Look.
private struct VideoPreview: View {
    let url: URL
    let poster: URL?
    let revision: Int

    @Environment(LibraryStore.self) private var store
    @State private var image: NSImage?
    @State private var player: LoopingPlayer?

    private struct Key: Equatable {
        let url: URL
        let revision: Int
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            }
            if let player {
                PlayerLayerView(player: player.player)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: InspectorMetrics.previewRadius, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { store.toggleQuickLook() }
        .help("Click to open in Quick Look")
        .accessibilityLabel("Preview")
        .accessibilityAddTraits(.isButton)
        .task(id: Key(url: url, revision: revision)) {
            player?.stop()
            player = nil
            image = ThumbnailCache.cached(poster)
            if image == nil {
                image = await ThumbnailCache.image(at: poster)
            }
            guard !Task.isCancelled else { return }
            player = LoopingPlayer(url: url)
        }
        .onDisappear {
            player?.stop()
            player = nil
        }
    }
}

/// The video's name: a label that becomes a text field when clicked. A resident text
/// field would take the window's first responder and sit in editing mode.
private struct InspectorNameField: View {
    let entryID: String
    let name: String

    @Environment(LibraryStore.self) private var store
    @State private var draft = ""
    @State private var isEditing = false
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if isEditing {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onSubmit { finish(commit: true) }
                    .onExitCommand { finish(commit: false) }
                    .onChange(of: isFocused) { _, focused in
                        if !focused {
                            finish(commit: true)
                        }
                    }
                    .task { isFocused = true }
            } else {
                Text(verbatim: name)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        draft = name
                        isEditing = true
                    }
                    .help("Click to rename — the name also shows in the System Settings wallpaper picker")
            }
        }
        .font(.headline)
        .padding(.vertical, 2)
        .padding(.horizontal, 5)
        .background(
            isEditing || isHovered ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear),
            in: RoundedRectangle(cornerRadius: 5, style: .continuous),
        )
        .padding(.horizontal, -5)
        .onHover { isHovered = $0 }
    }

    private func finish(commit: Bool) {
        guard isEditing else { return }
        isEditing = false
        guard commit, store.videoSelection == [entryID] else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != name else { return }
        store.renameVideo(entryID: entryID, to: trimmed)
    }
}
