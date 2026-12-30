import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum ViewportMath {
    static func clampedOrigin(
        _ requested: CGPoint,
        canvasSize: CGSize,
        viewportSize: CGSize
    ) -> CGPoint {
        CGPoint(
            x: min(max(requested.x, 0), max(canvasSize.width - viewportSize.width, 0)),
            y: min(max(requested.y, 0), max(canvasSize.height - viewportSize.height, 0))
        )
    }

    static func pannedOrigin(
        from start: CGPoint,
        translation: CGSize,
        canvasSize: CGSize,
        viewportSize: CGSize
    ) -> CGPoint {
        clampedOrigin(
            CGPoint(
                x: start.x - translation.width,
                y: start.y - translation.height
            ),
            canvasSize: canvasSize,
            viewportSize: viewportSize
        )
    }

    static func wheelZoomFactor(deltaY: CGFloat) -> Double {
        pow(1.12, Double(min(max(deltaY, -4), 4)))
    }

    static func nearlyEqual(_ lhs: CGPoint, _ rhs: CGPoint) -> Bool {
        abs(lhs.x - rhs.x) < 0.75 && abs(lhs.y - rhs.y) < 0.75
    }
}

enum ImageProcessingClipboard {
    static let pasteboardType = NSPasteboard.PasteboardType(
        "fyi.seiza.mac.processing-recipe"
    )

    enum ClipboardError: LocalizedError {
        case noRecipe
        case invalidRecipe(String)

        var errorDescription: String? {
            switch self {
            case .noRecipe:
                "The clipboard does not contain Seiza image adjustments."
            case .invalidRecipe(let message):
                "The copied adjustments could not be read: \(message)"
            }
        }
    }

    static func copy(
        _ processing: FITSImageProcessingConfiguration,
        to pasteboard: NSPasteboard = .general
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(ProcessingRecipe(processing))
        pasteboard.clearContents()
        pasteboard.setData(data, forType: pasteboardType)
        pasteboard.setString(String(decoding: data, as: UTF8.self), forType: .string)
    }

    static func read(
        from pasteboard: NSPasteboard = .general
    ) throws -> FITSImageProcessingConfiguration {
        let data = pasteboard.data(forType: pasteboardType)
            ?? pasteboard.string(forType: .string)?.data(using: .utf8)
        guard let data else { throw ClipboardError.noRecipe }
        do {
            return try ProcessingRecipe.decode(data)
        } catch {
            throw ClipboardError.invalidRecipe(error.localizedDescription)
        }
    }
}

final class ImageProcessingClipboardCoordinator: ObservableObject {
    @Published private(set) var copyRequestNumber = 0
    @Published private(set) var pasteRequestNumber = 0

    func requestCopy() {
        copyRequestNumber &+= 1
    }

    func requestPaste() {
        pasteRequestNumber &+= 1
    }
}

final class ImageEditCommandCoordinator: ObservableObject {
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var undoRequestNumber = 0
    @Published private(set) var redoRequestNumber = 0
    var availabilityDidChange: (() -> Void)?

    func updateAvailability(canUndo: Bool, canRedo: Bool) {
        guard self.canUndo != canUndo || self.canRedo != canRedo else { return }
        self.canUndo = canUndo
        self.canRedo = canRedo
        availabilityDidChange?()
    }

    func requestUndo() {
        guard canUndo else { return }
        undoRequestNumber &+= 1
    }

    func requestRedo() {
        guard canRedo else { return }
        redoRequestNumber &+= 1
    }
}

private extension DeepSkyCatalog {
    var overlayColor: Color {
        switch self {
        case .messier: Color(red: 242.0 / 255.0, green: 202.0 / 255.0, blue: 114.0 / 255.0)
        case .ngc: Color(red: 85.0 / 255.0, green: 207.0 / 255.0, blue: 1)
        case .ic: Color(red: 114.0 / 255.0, green: 223.0 / 255.0, blue: 185.0 / 255.0)
        case .sharplessVDB: Color(red: 238.0 / 255.0, green: 154.0 / 255.0, blue: 120.0 / 255.0)
        case .lbn: Color(red: 162.0 / 255.0, green: 217.0 / 255.0, blue: 111.0 / 255.0)
        case .cederblad: Color(red: 112.0 / 255.0, green: 215.0 / 255.0, blue: 208.0 / 255.0)
        case .darkNebulae: Color(red: 180.0 / 255.0, green: 163.0 / 255.0, blue: 240.0 / 255.0)
        case .supernovaRemnants: Color(red: 241.0 / 255.0, green: 135.0 / 255.0, blue: 130.0 / 255.0)
        case .ugc: Color(red: 121.0 / 255.0, green: 175.0 / 255.0, blue: 245.0 / 255.0)
        case .pgc: Color(red: 161.0 / 255.0, green: 174.0 / 255.0, blue: 216.0 / 255.0)
        case .other: Color(red: 193.0 / 255.0, green: 209.0 / 255.0, blue: 211.0 / 255.0)
        }
    }
}

final class StackImagesCommandCoordinator: ObservableObject {
    @Published private(set) var requestNumber = 0
    func requestStack() { requestNumber &+= 1 }
}

struct ViewerView: View {
    let urls: [URL]
    let initialImageURL: URL
    let browserCollection: ImageBrowserCollection
    let sourceAccessURLs: [URL]
    let scanIssues: [ImageCollection.ScanIssue]
    let collectionName: String?
    let showsImageBrowser: Bool
    let exportCoordinator: ImageExportCoordinator
    let editCoordinator: ImageEditCommandCoordinator
    let processingClipboardCoordinator: ImageProcessingClipboardCoordinator
    let stackCommandCoordinator: StackImagesCommandCoordinator
    let onSelectionChange: (URL) -> Void
    let onFileTitle: (String) -> Void
    let onOpenLayers: ([AIFileDocument]) -> Void
    @State private var fileDocuments: [Int: AIFileDocument]
    let onDropURLs: ([URL]) -> Void
    let onStackComplete: (ImageStackBatchResult) -> Void

    @State private var selectedIndex: Int
    @State private var model: ImageDocumentModel
    @State private var previousImages = PreviousImageCache()
    @State private var showInspector = false
    @State private var showImageBrowser: Bool
    @State private var isDropTarget = false
    @State private var stackWindowID = UUID()
    @State private var showsProjectAnalysis = false
    @AppStorage private var preferredBrowserGrouping: ImageBrowserGrouping
    @State private var browserGrouping: ImageBrowserGrouping

    init(
        urls: [URL],
        directories: [URL] = [],
        scanIssues: [ImageCollection.ScanIssue] = [],
        collectionName: String? = nil,
        initialIndex: Int = 0,
        showsImageBrowser: Bool = false,
        exportCoordinator: ImageExportCoordinator,
        editCoordinator: ImageEditCommandCoordinator,
        processingClipboardCoordinator: ImageProcessingClipboardCoordinator,
        stackCommandCoordinator: StackImagesCommandCoordinator,
        fileDocument: AIFileDocument? = nil,
        onSelectionChange: @escaping (URL) -> Void = { _ in },
        onFileTitle: @escaping (String) -> Void = { _ in },
        onOpenLayers: @escaping ([AIFileDocument]) -> Void = { _ in },
        onDropURLs: @escaping ([URL]) -> Void = { _ in },
        onStackComplete: @escaping (ImageStackBatchResult) -> Void = { _ in }
    ) {
        self.urls = urls
        self.sourceAccessURLs = directories
        self.scanIssues = scanIssues
        self.collectionName = collectionName
        let collection = ImageBrowserCollection(urls: urls, directories: directories)
        browserCollection = collection
        let grouping = AppStorage(wrappedValue: ImageBrowserGrouping.path, "imageBrowserGrouping")
        _preferredBrowserGrouping = grouping
        // Lists can span unrelated folders. Always expose those source folders on import,
        // even when a previous collection was grouped by filter, format, or not at all.
        let initialGrouping: ImageBrowserGrouping = collectionName == nil ? grouping.wrappedValue : .path
        _browserGrouping = State(initialValue: initialGrouping)
        self.showsImageBrowser = showsImageBrowser
        self.exportCoordinator = exportCoordinator
        self.editCoordinator = editCoordinator
        self.processingClipboardCoordinator = processingClipboardCoordinator
        self.stackCommandCoordinator = stackCommandCoordinator
        self.onSelectionChange = onSelectionChange
        self.onFileTitle = onFileTitle
        self.onOpenLayers = onOpenLayers
        self.onDropURLs = onDropURLs
        self.onStackComplete = onStackComplete
        let order = collection.groups(for: showsImageBrowser ? initialGrouping : .none)
            .flatMap(\.imageIndices)
        let selectedIndex = order[min(max(initialIndex, 0), max(order.count - 1, 0))]
        initialImageURL = urls[selectedIndex]
        _selectedIndex = State(initialValue: selectedIndex)
        _fileDocuments = State(initialValue: fileDocument.map { [selectedIndex: $0] } ?? [:])
        _model = State(initialValue: ImageDocumentModel(url: initialImageURL, fileDocument: fileDocument))
        _showImageBrowser = State(initialValue: showsImageBrowser)
    }

    var body: some View {
        let order = browsingIndices
        let position = order.firstIndex(of: selectedIndex) ?? 0
        HSplitView {
            if showsImageBrowser && showImageBrowser {
                ImageBrowserDrawer(
                    collection: browserCollection,
                    scanIssues: scanIssues,
                    collectionName: collectionName,
                    grouping: $browserGrouping,
                    selectedIndex: $selectedIndex,
                    select: select
                )
                .frame(minWidth: 190, idealWidth: 230, maxWidth: 320)
            }

            ImagePageView(
                model: model,
                exportCoordinator: exportCoordinator,
                editCoordinator: editCoordinator,
                processingClipboardCoordinator: processingClipboardCoordinator,
                showInspector: $showInspector,
                position: position + 1,
                itemCount: urls.count,
                canGoPrevious: position > 0,
                canGoNext: position + 1 < order.count,
                goPrevious: { move(by: -1) },
                goNext: { move(by: 1) },
                applyFile: { [source = model] output, notes in
                    guard model === source else { return }
                    applyFile(output, notes: notes)
                },
                revertFile: revertFile,
                onFileTitle: onFileTitle
            )
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.tint, style: StrokeStyle(lineWidth: 3, dash: [8]))
                .padding(8)
                .opacity(isDropTarget ? 1 : 0)
                .allowsHitTesting(false)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            onDropURLs(urls)
            return true
        } isTargeted: { isDropTarget = $0 }
        .onAppear {
            if let document = model.fileDocument { onFileTitle(document.title) }
            else { onSelectionChange(currentURL) }
        }
        .onChange(of: browserGrouping) { _, grouping in
            preferredBrowserGrouping = grouping
        }
        .onReceive(stackCommandCoordinator.$requestNumber.dropFirst()) { _ in
            presentStack()
        }
        .toolbar {
            if showsImageBrowser {
                ToolbarItem(placement: .navigation) {
                    Button {
                        showImageBrowser.toggle()
                    } label: {
                        Label("Image Browser", systemImage: "sidebar.left")
                    }
                    .help(showImageBrowser ? "Hide Image Browser" : "Show Image Browser")
                }

            }
            ToolbarItem {
                Button {
                    presentStack()
                } label: {
                    Label("Stack Images", systemImage: "square.stack.3d.up")
                }
                .help("Stack Images…")
            }
            ToolbarItem {
                Button {
                    showsProjectAnalysis = true
                } label: {
                    Label("Analysis Report", systemImage: "chart.bar.doc.horizontal")
                }
                .disabled(stackableURLs.isEmpty)
                .help("Analyze the open FITS or XISF collection")
            }
        }
        .sheet(isPresented: $showsProjectAnalysis) {
            ProjectAnalysisSheet(inputs: stackableURLs, accessURLs: sourceAccessURLs)
        }
    }

    private func presentStack() {
        ImageStackWindowController.present(id: stackWindowID, urls: stackableURLs,
            sourceAccessURLs: sourceAccessURLs, onComplete: onStackComplete)
    }

    private var currentURL: URL {
        urls[selectedIndex]
    }

    var stackableURLs: [URL] {
        urls.filter(ImageCollection.isStackableImage)
    }

    private var browsingIndices: [Int] {
        browserCollection.groups(for: showsImageBrowser ? browserGrouping : .none)
            .flatMap(\.imageIndices)
    }

    private func move(by offset: Int) {
        let order = browsingIndices
        guard let position = order.firstIndex(of: selectedIndex) else { return }
        let newPosition = min(max(position + offset, 0), order.count - 1)
        select(order[newPosition])
    }

    private func applyFile(_ output: AIFileResult, notes: [String]) {
        let original = model.fileDocument?.original ?? model.url
        let name = model.fileDocument?.name ?? model.url.lastPathComponent
        let documents = output.layers.map {
            AIFileDocument(result: output, layer: $0, original: original,
                           stem: (name as NSString).deletingPathExtension, notes: notes)
        }
        guard let primary = documents.first else { return }
        fileDocuments[selectedIndex] = primary
        model = ImageDocumentModel(url: primary.url, processingConfiguration: model.processingConfiguration,
            stretchHistory: model.stretchHistory, linearProcessingHistory: model.linearProcessingHistory,
            fileDocument: primary)
        onFileTitle(primary.title)
        onOpenLayers(Array(documents.dropFirst()))
    }

    private func revertFile() {
        guard let original = fileDocuments.removeValue(forKey: selectedIndex)?.original else { return }
        model = ImageDocumentModel(url: original)
        onSelectionChange(original)
    }

    private func select(_ index: Int) {
        guard urls.indices.contains(index), index != selectedIndex else { return }
        let carriesProcessing = showsImageBrowser
            && SeizaCore.isDisplayProduct(urls[index]) == SeizaCore.isDisplayProduct(model.url)
        let processing = carriesProcessing ? model.processingConfiguration : nil
        let stretchHistory = carriesProcessing ? model.stretchHistory : nil
        let linearProcessingHistory = carriesProcessing ? model.linearProcessingHistory : nil
        let previousFrame = previousImages.exchange(with: carriesProcessing ? model.navigationFrame : nil)
        selectedIndex = index
        let document = fileDocuments[index]
        model = ImageDocumentModel(
            url: document?.url ?? urls[index],
            processingConfiguration: processing,
            stretchHistory: stretchHistory,
            linearProcessingHistory: linearProcessingHistory,
            previousFrame: carriesProcessing ? previousFrame : nil,
            fileDocument: document
        )
        if let document { onFileTitle(document.title) }
        else { onSelectionChange(urls[index]) }
    }
}

private struct ImageBrowserDrawer: View {
    let collection: ImageBrowserCollection
    let scanIssues: [ImageCollection.ScanIssue]
    let collectionName: String?
    @Binding var grouping: ImageBrowserGrouping
    @Binding var selectedIndex: Int
    let select: (Int) -> Void

    @State private var collapsedGroups = Set<String>()
    @State private var showsScanIssues = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Images")
                    .font(.headline)
                Spacer()
                Text(collection.urls.count.formatted())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            if let collectionName {
                Text(collectionName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }

            Picker("Group by", selection: $grouping) {
                ForEach(ImageBrowserGrouping.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .help("Group images by folder path, file type, or filter detected in the filename")

            if !scanIssues.isEmpty {
                Button {
                    showsScanIssues = true
                } label: {
                    Label(
                        "\(scanIssues.count) \(scanIssues.count == 1 ? "item" : "items") skipped",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.orange)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                .help("Some entries were missing, invalid, unsupported, or unreadable. Show details.")
                .popover(isPresented: $showsScanIssues, arrowEdge: .leading) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Skipped Files and Folders")
                            .font(.headline)
                        Text("These entries were missing, invalid, unsupported, or unreadable. Other images are still available.")
                            .font(.callout)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(scanIssues) { issue in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(issue.url.path)
                                            .font(.caption.weight(.semibold))
                                        if let line = issue.line {
                                            Text("\(issue.list?.lastPathComponent ?? "List"), line \(line)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(issue.message)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .frame(maxHeight: 240)
                    }
                    .padding(16)
                    .frame(width: 360)
                }
            }

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(collection.groups(for: grouping)) { group in
                            Section {
                                if !collapsedGroups.contains(group.id) {
                                    ForEach(group.imageIndices, id: \.self) { index in
                                        Button {
                                            select(index)
                                        } label: {
                                            ImageBrowserRow(
                                                url: collection.urls[index],
                                                parentPath: grouping == .path
                                                    ? nil : collection.parentPaths[index],
                                                isSelected: index == selectedIndex
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .id(index)
                                        .help(collection.urls[index].path)
                                        .accessibilityLabel(collection.urls[index].path)
                                        .accessibilityValue(index == selectedIndex ? "Selected" : "")
                                    }
                                }
                            } header: {
                                if grouping != .none {
                                    groupHeader(group)
                                }
                            }
                        }
                    }
                    .padding(8)
                    .id(grouping)
                }
                .onAppear {
                    revealSelection(using: proxy)
                }
                .onChange(of: selectedIndex) { _, _ in
                    revealSelection(using: proxy)
                }
                .onChange(of: grouping) { _, _ in
                    revealSelection(using: proxy)
                }
            }
        }
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Image Browser")
    }

    private func groupHeader(_ group: ImageBrowserGroup) -> some View {
        let isCollapsed = collapsedGroups.contains(group.id)
        return Button {
            if isCollapsed {
                collapsedGroups.remove(group.id)
            } else {
                collapsedGroups.insert(group.id)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .frame(width: 10)
                Image(systemName: grouping.systemImage)
                    .foregroundStyle(.secondary)
                Text(group.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(group.imageIndices.count.formatted())
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(group.title)
        .accessibilityLabel("\(group.title), \(group.imageIndices.count) images")
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
        .accessibilityHint(isCollapsed ? "Expand group" : "Collapse group")
    }

    private func revealSelection(using proxy: ScrollViewProxy) {
        if let group = collection.groups(for: grouping).first(where: {
            $0.imageIndices.contains(selectedIndex)
        }) {
            collapsedGroups.remove(group.id)
        }
        let index = selectedIndex
        // Wait for an expanded group's rows to enter the layout before scrolling.
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.18)) {
                proxy.scrollTo(index, anchor: .center)
            }
        }
        prefetch(around: index)
    }

    private func prefetch(around index: Int) {
        let order = collection.groups(for: grouping).flatMap(\.imageIndices)
        guard let position = order.firstIndex(of: index) else { return }
        let lowerBound = max(position - 4, order.startIndex)
        let upperBound = min(position + 5, order.endIndex)
        ImageThumbnailCache.prefetch(order[lowerBound..<upperBound].map { collection.urls[$0] })
    }
}

private struct ImageBrowserRow: View {
    let url: URL
    let parentPath: String?
    let isSelected: Bool

    @StateObject private var model: ImageThumbnailModel

    init(url: URL, parentPath: String?, isSelected: Bool) {
        self.url = url
        self.parentPath = parentPath
        self.isSelected = isSelected
        _model = StateObject(wrappedValue: ImageThumbnailModel(url: url))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 5)
                    .fill(.black.opacity(0.92))

                if let image = model.image {
                    Image(decorative: image, scale: 1)
                        .interpolation(.high)
                        .resizable()
                        .scaledToFit()
                } else if model.failed {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 5))

            Text(url.lastPathComponent)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let parentPath {
                Text(parentPath)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isSelected ? Color.accentColor.opacity(0.22) : .clear)
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(Color.accentColor.opacity(0.8), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
    }
}

private final class ImageThumbnailModel: ObservableObject {
    @Published private(set) var image: CGImage?
    @Published private(set) var failed = false

    init(url: URL) {
        ImageThumbnailCache.loadOrRender(for: url) { [weak self] thumbnail in
            if let thumbnail {
                self?.image = thumbnail
            } else {
                self?.failed = true
            }
        }
    }
}

@MainActor
private final class StretchPanelPresenter: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var isPresented = false

    private var panel: NSPanel?

    func present<Content: View>(
        title: String,
        relativeTo parentWindow: NSWindow?,
        content: () -> Content
    ) {
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 650),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior.insert(.fullScreenAuxiliary)
        panel.minSize = NSSize(width: 430, height: 460)
        panel.contentViewController = NSHostingController(rootView: content())
        panel.delegate = self
        position(panel, relativeTo: parentWindow)

        self.panel = panel
        isPresented = true
        panel.makeKeyAndOrderFront(nil)
    }

    func orderFront() {
        panel?.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSPanel === panel else { return }
        panel?.contentViewController = nil
        panel = nil
        isPresented = false
    }

    private func position(_ panel: NSPanel, relativeTo parentWindow: NSWindow?) {
        guard let parentWindow, let visibleFrame = parentWindow.screen?.visibleFrame else {
            panel.center()
            return
        }

        let panelSize = panel.frame.size
        let preferredRight = parentWindow.frame.maxX + 12
        let preferredLeft = parentWindow.frame.minX - panelSize.width - 12
        let x: CGFloat
        if preferredRight + panelSize.width <= visibleFrame.maxX {
            x = preferredRight
        } else {
            x = max(preferredLeft, visibleFrame.minX)
        }
        let y = min(
            max(parentWindow.frame.maxY - panelSize.height, visibleFrame.minY),
            visibleFrame.maxY - panelSize.height
        )
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

private struct ImagePageView: View {
    private static let zoomRange = 0.00001...8.0
    private static let zoomStep = 1.25

    private enum StretchEditorPresentation {
        case popover
        case panel
    }

    private struct CanvasMetrics {
        let imageSize: CGSize
        let canvasSize: CGSize
        let imageOrigin: CGPoint
    }

    private struct ZoomAnchor {
        let viewportPoint: CGPoint
        let imagePoint: CGPoint
    }

    let position: Int
    let itemCount: Int
    let canGoPrevious: Bool
    let canGoNext: Bool
    let goPrevious: () -> Void
    let goNext: () -> Void
    let applyFile: (AIFileResult, [String]) -> Void
    let revertFile: () -> Void
    let onFileTitle: (String) -> Void
    @State private var showFileTools = false
    @StateObject private var fileOperation = AIFileOperation()

    @Environment(\.displayScale) private var displayScale
    @ObservedObject private var model: ImageDocumentModel
    @ObservedObject private var exportCoordinator: ImageExportCoordinator
    @ObservedObject private var editCoordinator: ImageEditCommandCoordinator
    @ObservedObject private var processingClipboardCoordinator: ImageProcessingClipboardCoordinator
    @ObservedObject private var catalogSetup = CatalogSetupController.shared
    @State private var zoom = 1.0
    @State private var pinchStartZoom: Double?
    @State private var pinchAnchor: ZoomAnchor?
    @State private var scrollPosition = ScrollPosition()
    @State private var visibleContentOrigin = CGPoint.zero
    @State private var requestedContentOrigin: CGPoint?
    @State private var dragStartOrigin: CGPoint?
    @Binding private var showInspector: Bool
    @State private var viewportSize = CGSize.zero
    @State private var isFitToWindow = true
    @State private var showDeepSky = true
    @State private var showNamedStars = true
    @State private var showTransients = true
    @State private var showHistoricalTransients = false
    @State private var showMinorBodies = true
    @State private var showCoordinateGrid = true
    @State private var showCatalogOutlines = true
    @State private var showObjectLabels = true
    @State private var showDetectedStars = false
    @State private var showFieldStars = false
    @State private var showFieldCenter = true
    @State private var showMeasuredStars = false
    @State private var showSensorTilt = false
    @State private var showParallelogramTilt = false
    @State private var showTriangleTilt = false
    @State private var hiddenDeepSkyCatalogs = Set<DeepSkyCatalog>()
    @State private var isExporting = false
    @State private var exportError: String?
    @State private var wcsExportError: String?
    @State private var imageClipboardError: String?
    @State private var copiesImageWhenPreviewFinishes = false
    @State private var processingClipboardError: String?
    @State private var showStretchControls = false
    @State private var stretchDraftStages = [FITSStretchConfiguration.default]
    @State private var selectedStretchStageIndex = 0
    @State private var aiDraft: AIProcessing?
    @State private var aiRegion: AIRegion?
    @State private var aiFullPreview = false
    @State private var aiShowOutline = true
    @State private var backgroundDraft: FITSBackgroundConfiguration?
    @State private var deconvolutionDraft: FITSDeconvolutionConfiguration?
    @State private var isPickingSymmetryPoint = false
    @State private var returnsToStretchPanelAfterPicking = false
    @StateObject private var stretchPanelPresenter = StretchPanelPresenter()

    init(
        model: ImageDocumentModel,
        exportCoordinator: ImageExportCoordinator,
        editCoordinator: ImageEditCommandCoordinator,
        processingClipboardCoordinator: ImageProcessingClipboardCoordinator,
        showInspector: Binding<Bool>,
        position: Int,
        itemCount: Int,
        canGoPrevious: Bool,
        canGoNext: Bool,
        goPrevious: @escaping () -> Void,
        goNext: @escaping () -> Void,
        applyFile: @escaping (AIFileResult, [String]) -> Void,
        revertFile: @escaping () -> Void,
        onFileTitle: @escaping (String) -> Void
    ) {
        self.position = position
        self.itemCount = itemCount
        self.canGoPrevious = canGoPrevious
        self.canGoNext = canGoNext
        self.goPrevious = goPrevious
        self.goNext = goNext
        self.applyFile = applyFile
        self.revertFile = revertFile
        self.onFileTitle = onFileTitle
        _showInspector = showInspector
        _model = ObservedObject(wrappedValue: model)
        _exportCoordinator = ObservedObject(wrappedValue: exportCoordinator)
        _editCoordinator = ObservedObject(wrappedValue: editCoordinator)
        _processingClipboardCoordinator = ObservedObject(
            wrappedValue: processingClipboardCoordinator
        )
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                imagePane
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                if let document = model.fileDocument {
                    Divider()
                    AIFileSaveBar(document: document, operation: fileOperation,
                                  revert: revertFile, titleChanged: onFileTitle)
                        .disabled(showStretchControls || stretchPanelPresenter.isPresented)
                }
            }
            if showFileTools {
                AIFileToolControls(model: model, operation: fileOperation,
                    editing: showStretchControls || stretchPanelPresenter.isPresented,
                    apply: applyFile, close: { showFileTools = false })
                    .frame(minWidth: 290, idealWidth: 315, maxWidth: 390)
            }
            if showInspector {
                InspectorView(
                    model: model,
                    onSolve: startSolve,
                    onAnalyze: startStarAnalysis,
                    onExportWCS: presentWCSExportPanel
                )
                    .frame(minWidth: 260, idealWidth: 310, maxWidth: 390)
            }
        }
        .toolbar {
            ToolbarItemGroup {
                if itemCount > 1 {
                    Button(action: goPrevious) {
                        Label("Previous Image", systemImage: "chevron.left")
                    }
                    .disabled(!canGoPrevious)
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .help("Previous Image (←)")

                    ZStack {
                        Text("\(itemCount) of \(itemCount)")
                            .hidden()
                            .accessibilityHidden(true)
                        Text("\(position) of \(itemCount)")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Image \(position) of \(itemCount)")
                    }
                    .font(.callout.monospacedDigit())
                    .fixedSize()

                    Button(action: goNext) {
                        Label("Next Image", systemImage: "chevron.right")
                    }
                    .disabled(!canGoNext)
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .help("Next Image (→)")
                }

                Button(action: performUndo) {
                    Label("Undo Stretch", systemImage: "arrow.uturn.backward")
                }
                .disabled(!editCoordinator.canUndo)
                .help("Undo Last Stretch (⌘Z)")

                Button(action: performRedo) {
                    Label("Redo Stretch", systemImage: "arrow.uturn.forward")
                }
                .disabled(!editCoordinator.canRedo)
                .help("Redo Stretch (⇧⌘Z)")

                Button {
                    if stretchPanelPresenter.isPresented {
                        stretchPanelPresenter.orderFront()
                    } else {
                        beginStretchEditing()
                        showStretchControls.toggle()
                    }
                } label: {
                    Label("Processing", systemImage: "slider.horizontal.3")
                }
                .disabled(!model.supportsAstronomyProcessing || fileOperation.busy)
                .help(
                    model.supportsAstronomyProcessing
                        ? "Stretch: \(model.stretchConfiguration.type.title)"
                        : "Processing is available for FITS and XISF images"
                )
                .popover(isPresented: $showStretchControls, arrowEdge: .bottom) {
                    stretchEditor(presentation: .popover)
                }

                Button { showFileTools.toggle() } label: {
                    Label("Linear Tools", systemImage: "wand.and.stars")
                }
                .disabled(!AIRestoration.supported || (!showFileTools && !model.supportsAstronomyProcessing))
                .help(AIRestoration.supported ? "Sharpen or remove stars from the full linear image" : "Requires Apple silicon")

                Button {
                    startSolve()
                } label: {
                    if isSolving {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Solving image")
                    } else {
                        Label("Solve", systemImage: "scope")
                    }
                }
                .disabled(isSolving || model.image == nil)
                .help(solveHelp)

                if model.frameProbe?.role == CalibrationFrameRole.flat {
                    Button {
                        showInspector = true
                        model.inspectFlat(options: model.flatInspectionOptions)
                    } label: { Label("Inspect Flat", systemImage: "circle.lefthalf.filled") }
                    .disabled(model.image == nil || model.flatIsInspecting || model.flatInspectionOptions.validationMessage != nil)
                    .help("Measure flat illumination, clipping and dust in the linear source")
                } else {
                    Button {
                        startStarAnalysis()
                    } label: {
                        if isAnalyzingStars {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel("Analyzing stars")
                        } else {
                            Label("Analyze", systemImage: "star.circle")
                        }
                    }
                    .disabled(isAnalyzingStars || model.image == nil || !supportsStarAnalysis)
                    .help("Measure stars, field tilt, and curvature in the source image")
                }

                Menu {
                    Toggle("Measured Stars", isOn: $showMeasuredStars)
                        .disabled(starAnalysisModel == nil)
                    Toggle("Sensor Tilt Grid", isOn: $showSensorTilt)
                        .disabled(starAnalysisModel == nil)
                    Toggle("Parallelogram Tilt Diagram", isOn: $showParallelogramTilt)
                        .disabled(starAnalysisModel?.tiltPerimeter == nil)
                    Toggle("Triangle Tilt Diagram", isOn: $showTriangleTilt)
                        .disabled(starAnalysisModel?.triangleTilt == nil)

                    Divider()

                    Toggle(overlayLabel("Deep Sky", key: "deep_sky"), isOn: $showDeepSky)
                        .disabled(!overlayAvailable("deep_sky"))
                        .help(overlayHelp("deep_sky"))
                    Toggle(
                        overlayLabel("Named Stars", key: "named_stars"),
                        isOn: $showNamedStars
                    )
                    .disabled(!overlayAvailable("named_stars"))
                    .help(overlayHelp("named_stars"))
                    Toggle(
                        overlayLabel("Transients", key: "transients"),
                        isOn: $showTransients
                    )
                    .disabled(!overlayAvailable("transients"))
                    .help(overlayHelp("transients"))
                    Toggle(
                        overlayLabel("Older Transients", key: "historical_transients"),
                        isOn: $showHistoricalTransients
                    )
                    .disabled(!showTransients || !overlayAvailable("historical_transients"))
                    .help(overlayHelp("historical_transients"))
                    Toggle(
                        overlayLabel("Solar System", key: "minor_bodies"),
                        isOn: $showMinorBodies
                    )
                    .disabled(!overlayAvailable("minor_bodies"))
                    .help(overlayHelp("minor_bodies"))

                    Menu {
                        ForEach(availableDeepSkyCatalogs) { catalog in
                            Toggle(isOn: catalogVisibility(catalog)) {
                                Label {
                                    Text("\(catalog.title) · \(deepSkyCatalogCount(catalog))")
                                } icon: {
                                    Image(systemName: "circle.fill")
                                        .foregroundStyle(catalog.overlayColor)
                                }
                            }
                        }
                    } label: {
                        Text("Deep-Sky Catalogs")
                    }
                    .disabled(!showDeepSky || availableDeepSkyCatalogs.isEmpty)

                    Toggle("Detailed OpenNGC Outlines", isOn: $showCatalogOutlines)
                        .disabled(!showDeepSky || !hasCatalogOutlines)
                    Toggle("Object Labels", isOn: $showObjectLabels)
                        .disabled(!hasVisibleObjectLayer)

                    Divider()

                    Toggle(
                        overlayLabel("Field Stars", key: "field_stars"),
                        isOn: $showFieldStars
                    )
                    .disabled(!overlayAvailable("field_stars"))
                    Toggle("RA / Dec Grid", isOn: $showCoordinateGrid)
                    Toggle("Field Center", isOn: $showFieldCenter)

                    Divider()

                    Toggle("Plate-Solve Detections", isOn: $showDetectedStars)

                    Divider()

                    Button("Hide All Overlays") {
                        showDeepSky = false
                        showNamedStars = false
                        showTransients = false
                        showHistoricalTransients = false
                        showMinorBodies = false
                        showObjectLabels = false
                        showDetectedStars = false
                        showFieldStars = false
                        showCoordinateGrid = false
                        showFieldCenter = false
                        showMeasuredStars = false
                        showSensorTilt = false
                        showParallelogramTilt = false
                        showTriangleTilt = false
                    }
                    .disabled(!hasVisibleOverlays && !hasVisibleStarAnalysisOverlays)
                } label: {
                    Label("Overlays", systemImage: "square.3.layers.3d")
                }
                .disabled(solvedSolution == nil && starAnalysisModel == nil)
                .help(solvedSolution == nil && starAnalysisModel == nil
                    ? "Solve or analyze the image to enable overlays"
                    : "Image Overlays")

                Button {
                    presentExportPanel()
                } label: {
                    if isExporting {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Exporting image")
                    } else {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                }
                .disabled(model.image == nil || isExporting)
                .help("Export Image…")

                Button {
                    ParallaxWindowController.present(model: model)
                } label: {
                    Label("Parallax Video", systemImage: "film")
                }
                .disabled(model.image == nil || model.isPreviewRendering)
                .help("Create Parallax Video…")

                Button {
                    changeZoom(by: 1 / Self.zoomStep)
                } label: {
                    Label("Zoom Out", systemImage: "minus.magnifyingglass")
                }
                .help("Zoom Out")
                .keyboardShortcut("-", modifiers: .command)

                Button {
                    fitToWindow()
                } label: {
                    Label("Zoom to Fit", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .help("Zoom to Fit")
                .keyboardShortcut("0", modifiers: .command)

                Button {
                    changeZoom(by: Self.zoomStep)
                } label: {
                    Label("Zoom In", systemImage: "plus.magnifyingglass")
                }
                .help("Zoom In")
                .keyboardShortcut("+", modifiers: .command)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                    .help("Show or hide the image inspector")
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
        .onChange(of: starAnalysisModel != nil) { _, hasAnalysis in
            if hasAnalysis {
                showMeasuredStars = true
                showSensorTilt = true
            }
        }
        .onChange(of: model.url) { _, _ in
            fileOperation.reset()
            showStretchControls = false
            stretchPanelPresenter.close()
            aiRegion = nil
            isPickingSymmetryPoint = false
            returnsToStretchPanelAfterPicking = false
            copiesImageWhenPreviewFinishes = false
            if model.fileDocument != nil {
                synchronizeEditAvailability()
                return
            }
            zoom = 1
            pinchStartZoom = nil
            pinchAnchor = nil
            scrollToOrigin()
            isFitToWindow = true
            if let image = model.image ?? model.previewImage {
                applyFitZoom(image: image, viewport: viewportSize)
            }
            synchronizeEditAvailability()
        }
        .onAppear {
            catalogSetup.refreshStatus()
            synchronizeEditAvailability()
        }
        .onDisappear {
            fileOperation.reset()
            stretchPanelPresenter.close()
        }
        .background { commandObservers }
        .alert(
            "Couldn’t Export Image",
            isPresented: Binding(
                get: { exportError != nil },
                set: { if !$0 { exportError = nil } }
            ),
            actions: {
                Button("OK", role: .cancel) {}
            },
            message: {
                Text(exportError ?? "An unknown error occurred.")
            }
        )
        .alert(
            "Couldn’t Export WCS",
            isPresented: Binding(
                get: { wcsExportError != nil },
                set: { if !$0 { wcsExportError = nil } }
            ),
            actions: {
                Button("OK", role: .cancel) {}
            },
            message: {
                Text(wcsExportError ?? "An unknown error occurred.")
            }
        )
        .alert("Processing Settings", isPresented: Binding(
            get: { model.processingNotice != nil },
            set: { if !$0 { model.processingNotice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.processingNotice ?? "") }
        .alert(
            "Couldn’t Copy or Paste Adjustments",
            isPresented: Binding(
                get: { processingClipboardError != nil },
                set: { if !$0 { processingClipboardError = nil } }
            ),
            actions: {
                Button("OK", role: .cancel) {}
            },
            message: {
                Text(processingClipboardError ?? "An unknown error occurred.")
            }
        )
        .alert(
            "Couldn’t Copy Image",
            isPresented: Binding(
                get: { imageClipboardError != nil },
                set: { if !$0 { imageClipboardError = nil } }
            ),
            actions: {
                Button("OK", role: .cancel) {}
            },
            message: {
                Text(imageClipboardError ?? "An unknown error occurred.")
            }
        )
    }

    private var commandObservers: some View {
        Color.clear
            .onChange(of: exportCoordinator.requestNumber) { _, _ in
                guard model.image != nil, !isExporting else {
                    NSSound.beep()
                    return
                }
                presentExportPanel()
            }
            .onChange(of: exportCoordinator.copyRequestNumber) { _, _ in
                requestImageCopy()
            }
            .onChange(of: exportCoordinator.parallaxRequestNumber) { _, _ in
                guard model.image != nil, !model.isPreviewRendering else { NSSound.beep(); return }
                ParallaxWindowController.present(model: model)
            }
            .onChange(of: editCoordinator.undoRequestNumber) { _, _ in
                performUndo()
            }
            .onChange(of: editCoordinator.redoRequestNumber) { _, _ in
                performRedo()
            }
            .onChange(of: model.stretchHistory) { _, _ in
                synchronizeEditAvailability()
            }
            .onChange(of: model.supportsAstronomyProcessing) { _, _ in
                synchronizeEditAvailability()
            }
            .onChange(of: model.isPreviewRendering) { _, isRendering in
                guard !isRendering, copiesImageWhenPreviewFinishes else { return }
                copiesImageWhenPreviewFinishes = false
                copyFullResolutionImage()
            }
            .onChange(of: processingClipboardCoordinator.copyRequestNumber) { _, _ in
                copyImageProcessing()
            }
            .onChange(of: processingClipboardCoordinator.pasteRequestNumber) { _, _ in
                pasteImageProcessing()
            }
            .allowsHitTesting(false)
    }

    private func requestImageCopy() {
        guard model.image != nil else {
            NSSound.beep()
            return
        }
        if model.isPreviewRendering {
            copiesImageWhenPreviewFinishes = true
        } else {
            copyFullResolutionImage()
        }
    }

    private func synchronizeEditAvailability() {
        editCoordinator.updateAvailability(
            canUndo: model.supportsAstronomyProcessing && model.stretchHistory.canUndo,
            canRedo: model.supportsAstronomyProcessing && model.stretchHistory.canRedo
        )
    }

    private func startSolve() {
        guard model.image != nil, !isSolving else {
            NSSound.beep()
            return
        }
        showInspector = true
        model.solve(catalogDirectory: CatalogAccess.resolve())
    }

    private func performUndo() {
        guard model.supportsAstronomyProcessing, model.stretchHistory.canUndo else { return }
        model.undoStretch()
        beginStretchEditing()
    }

    private func performRedo() {
        guard model.supportsAstronomyProcessing, model.stretchHistory.canRedo else { return }
        model.redoStretch()
        beginStretchEditing()
    }

    @MainActor
    private func copyFullResolutionImage() {
        if let previewError = model.previewError {
            imageClipboardError = previewError
            return
        }
        guard let image = model.fullResolutionDisplayImage else {
            NSSound.beep()
            return
        }
        let copiedImage: CGImage
        if overlayCompositingAvailable {
            guard let composited = renderExportImage(image: image) else {
                imageClipboardError = ImageExportError.couldNotComposite.localizedDescription
                return
            }
            copiedImage = composited
        } else {
            copiedImage = image
        }
        do {
            try ImageClipboard.copy(copiedImage)
        } catch {
            imageClipboardError = error.localizedDescription
        }
    }

    private func copyImageProcessing() {
        guard model.supportsAstronomyProcessing else {
            NSSound.beep()
            return
        }
        do {
            try ImageProcessingClipboard.copy(model.processingConfiguration)
        } catch {
            processingClipboardError = error.localizedDescription
        }
    }

    private func pasteImageProcessing() {
        guard model.supportsAstronomyProcessing else {
            NSSound.beep()
            return
        }
        do {
            let processing = try ImageProcessingClipboard.read()
            model.replaceStretchStack(
                with: processing.stretchStack,
                backgroundConfiguration: processing.backgroundConfiguration,
                deconvolution: processing.deconvolution, ai: processing.ai
            )
            beginStretchEditing()
        } catch {
            processingClipboardError = error.localizedDescription
        }
    }

    private func beginStretchEditing() {
        stretchDraftStages = model.stretchHistory.appliedStages
        selectedStretchStageIndex = stretchDraftStages.count - 1
        aiDraft = model.processingConfiguration.ai
        backgroundDraft = model.backgroundConfiguration
        deconvolutionDraft = model.deconvolutionConfiguration
    }

    private func stretchEditor(
        presentation: StretchEditorPresentation
    ) -> some View {
        FITSStretchControlsView(
            model: model,
            stages: $stretchDraftStages,
            selectedStageIndex: $selectedStretchStageIndex,
            background: $backgroundDraft,
            deconvolution: $deconvolutionDraft,
            ai: $aiDraft, region: $aiRegion, fullPreview: $aiFullPreview, showOutline: $aiShowOutline,
            undo: performUndo,
            redo: performRedo,
            pickSymmetryPoint: {
                returnsToStretchPanelAfterPicking = presentation == .panel
                dismissStretchEditor(presentation)
                isPickingSymmetryPoint = true
            },
            popOut: presentation == .popover ? { presentStretchPanel() } : nil,
            contentMaxHeight: presentation == .popover ? 520 : nil,
            preview: { stack, background, deconvolution, ai, region in
                model.preview(
                    stretchStack: stack,
                    backgroundConfiguration: background,
                    deconvolution: deconvolution,
                    ai: ai, region: region,
                    zoom: zoom,
                    displayScale: Double(displayScale)
                )
            },
            clearPreview: model.cancelPreview,
            save: { stack, background, deconvolution, ai in
                try await model.applyAndSave(.init(stretchStack: stack, backgroundConfiguration: background,
                                                   deconvolution: deconvolution, ai: ai))
                dismissStretchEditor(presentation)
            },
            cancel: {
                model.cancelPreview()
                dismissStretchEditor(presentation)
            }
        )
    }

    private func presentStretchPanel() {
        showStretchControls = false
        stretchPanelPresenter.present(
            title: "Processing — \(model.url.lastPathComponent)",
            relativeTo: NSApp.mainWindow
        ) {
            stretchEditor(presentation: .panel)
        }
    }

    private func dismissStretchEditor(_ presentation: StretchEditorPresentation) {
        switch presentation {
        case .popover:
            showStretchControls = false
        case .panel:
            stretchPanelPresenter.close()
        }
    }

    private func returnToStretchEditorAfterPicking() {
        isPickingSymmetryPoint = false
        if returnsToStretchPanelAfterPicking {
            returnsToStretchPanelAfterPicking = false
            presentStretchPanel()
        } else {
            showStretchControls = true
        }
    }

    @MainActor
    private func presentExportPanel() {
        guard let image = model.exportImage else {
            NSSound.beep()
            return
        }

        let overlaysAvailable = overlayCompositingAvailable
        let options = ImageExportOptions(overlaysAvailable: overlaysAvailable)
        let panel = NSSavePanel()
        panel.title = "Export Image"
        panel.prompt = "Export"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [options.format.contentType]
        panel.nameFieldStringValue = ((model.fileDocument?.name ?? model.url.lastPathComponent) as NSString).deletingPathExtension + "." + options.format.fileExtension
        panel.accessoryView = NSHostingView(
            rootView: ImageExportAccessoryView(
                options: options,
                overlaysAvailable: overlaysAvailable
            )
        )

        let formatObserver = options.$format.dropFirst().sink { format in
            panel.allowedContentTypes = [format.contentType]
            let stem = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = stem + "." + format.fileExtension
        }
        guard panel.runModal() == .OK, let destinationURL = panel.url else {
            withExtendedLifetime(formatObserver) {}
            return
        }
        withExtendedLifetime(formatObserver) {}

        let format = options.format
        let bitDepth = format.supportedBitDepths.contains(options.bitDepth)
            ? options.bitDepth
            : .eight
        let includesOverlays = options.includesVisibleOverlays && overlaysAvailable
        let exportedImage8: CGImage?
        let overlayImage: CGImage?
        switch bitDepth {
        case .eight:
            if includesOverlays {
                guard let composited = renderExportImage(image: image) else {
                    exportError = ImageExportError.couldNotComposite.localizedDescription
                    return
                }
                exportedImage8 = composited
            } else {
                exportedImage8 = image
            }
            overlayImage = nil
        case .sixteen:
            exportedImage8 = nil
            if includesOverlays {
                guard let overlay = renderExportOverlay(
                    sourceSize: CGSize(width: image.width, height: image.height)
                ) else {
                    exportError = ImageExportError.couldNotComposite.localizedDescription
                    return
                }
                overlayImage = overlay
            } else {
                overlayImage = nil
            }
        }

        isExporting = true
        let sourceURL = model.url
        let processing = model.processingConfiguration
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                switch bitDepth {
                case .eight:
                    guard let exportedImage8 else {
                        throw ImageExportError.couldNotComposite
                    }
                    try ImageFileWriter.write(
                        exportedImage8,
                        to: destinationURL,
                        format: format
                    )
                case .sixteen:
                    let accessing = sourceURL.startAccessingSecurityScopedResource()
                    defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }
                    let rendered = try SeizaCore.render16(
                        url: sourceURL,
                        processing: processing
                    )
                    let exportedImage = if let overlayImage {
                        try ImageFileWriter.compositing(overlayImage, over: rendered.image)
                    } else {
                        rendered.image
                    }
                    try ImageFileWriter.write(
                        exportedImage,
                        to: destinationURL,
                        format: format
                    )
                }
            }
            DispatchQueue.main.async {
                isExporting = false
                if case .failure(let error) = result {
                    exportError = error.localizedDescription
                }
            }
        }
    }

    @MainActor
    private func presentWCSExportPanel(_ solution: SolveResult) {
        let panel = NSSavePanel()
        panel.title = "Export WCS"
        panel.prompt = "Export"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [UTType(filenameExtension: "wcs") ?? .data]
        panel.nameFieldStringValue = WCSFileWriter.suggestedFilename(for: model.url)
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        do {
            try WCSFileWriter.write(solution.wcs, to: destinationURL)
        } catch {
            wcsExportError = error.localizedDescription
        }
    }

    @MainActor
    private func renderExportImage(
        image: CGImage
    ) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        let renderer = ImageRenderer(
            content: ExportImageView(
                image: image,
                solution: hasVisibleOverlays ? solvedSolution : nil,
                starAnalysis: starAnalysisModel,
                showsMeasuredStars: showMeasuredStars,
                showsSensorTilt: showSensorTilt,
                showsParallelogramTilt: showParallelogramTilt,
                showsTriangleTilt: showTriangleTilt,
                sourceSize: size,
                showsDeepSky: showDeepSky,
                showsNamedStars: showNamedStars,
                showsTransients: showTransients,
                showsHistoricalTransients: showHistoricalTransients,
                showsMinorBodies: showMinorBodies,
                showsCoordinateGrid: showCoordinateGrid,
                showsCatalogOutlines: showCatalogOutlines,
                showsObjectLabels: showObjectLabels,
                showsDetectedStars: showDetectedStars,
                showsFieldStars: showFieldStars,
                showsFieldCenter: showFieldCenter,
                hiddenDeepSkyCatalogs: hiddenDeepSkyCatalogs
            )
        )
        renderer.scale = 1
        renderer.isOpaque = true
        renderer.proposedSize = ProposedViewSize(size)
        return renderer.cgImage
    }

    @MainActor
    private func renderExportOverlay(
        sourceSize: CGSize
    ) -> CGImage? {
        let renderer = ImageRenderer(
            content: ZStack(alignment: .topLeading) {
                if let analysis = starAnalysisModel, showSensorTilt {
                    StarAnalysisOverlayView(
                        model: analysis,
                        sourceSize: sourceSize,
                        layer: .tiltGrid,
                        showsMeasuredStars: showMeasuredStars,
                        showsSensorTilt: showSensorTilt,
                        showsParallelogramTilt: showParallelogramTilt,
                        showsTriangleTilt: showTriangleTilt,
                        rendersAsynchronously: false
                    )
                    .frame(width: sourceSize.width, height: sourceSize.height)
                }
                if let solution = solvedSolution, hasVisibleOverlays {
                    SolveOverlayView(
                        solution: solution,
                        sourceSize: sourceSize,
                        showsDeepSky: showDeepSky,
                        showsNamedStars: showNamedStars,
                        showsTransients: showTransients,
                        showsHistoricalTransients: showHistoricalTransients,
                        showsMinorBodies: showMinorBodies,
                        showsCoordinateGrid: showCoordinateGrid,
                        showsCatalogOutlines: showCatalogOutlines,
                        showsObjectLabels: showObjectLabels,
                        showsDetectedStars: showDetectedStars,
                        showsFieldStars: showFieldStars,
                        showsFieldCenter: showFieldCenter,
                        hiddenDeepSkyCatalogs: hiddenDeepSkyCatalogs,
                        rendersAsynchronously: false
                    )
                    .frame(width: sourceSize.width, height: sourceSize.height)
                }
                if let analysis = starAnalysisModel, hasVisibleStarAnalysisOverlays {
                    StarAnalysisOverlayView(
                        model: analysis,
                        sourceSize: sourceSize,
                        layer: .markers,
                        showsMeasuredStars: showMeasuredStars,
                        showsSensorTilt: showSensorTilt,
                        showsParallelogramTilt: showParallelogramTilt,
                        showsTriangleTilt: showTriangleTilt,
                        rendersAsynchronously: false
                    )
                    .frame(width: sourceSize.width, height: sourceSize.height)
                }
            }
            .frame(width: sourceSize.width, height: sourceSize.height)
        )
        renderer.scale = 1
        renderer.isOpaque = false
        renderer.proposedSize = ProposedViewSize(sourceSize)
        return renderer.cgImage
    }

    private var solveHelp: String {
        if isSolving { return "Solving image…" }
        if let status = catalogSetup.status, !status.readyForSolving {
            return "Plate Solve — catalog setup required in Settings"
        }
        return "Plate Solve"
    }

    @ViewBuilder
    private var imagePane: some View {
        switch model.loadState {
        case .loading, .loaded:
            if let image = model.image {
                imageCanvas(image: image, showsLoadingIndicator: isLoading)
            } else if let previewImage = model.previewImage {
                imageCanvas(image: previewImage, showsLoadingIndicator: isLoading)
            } else {
                ProgressView("Reading image…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .failed(let message):
            ContentUnavailableView(
                "Couldn’t Open Image",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        }
    }

    private var isLoading: Bool {
        if case .loading = model.loadState { true } else { false }
    }

    private func imageCanvas(
        image: CGImage,
        showsLoadingIndicator: Bool
    ) -> some View {
        GeometryReader { geometry in
            let metrics = canvasMetrics(
                for: image,
                viewport: geometry.size,
                zoom: zoom
            )
            let effectiveOrigin = requestedContentOrigin ?? visibleContentOrigin
            let scrollCorrection = CGSize(
                width: visibleContentOrigin.x - effectiveOrigin.x,
                height: visibleContentOrigin.y - effectiveOrigin.y
            )

            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    Color.black
                    ZStack(alignment: .topLeading) {
                        Image(decorative: image, scale: 1)
                            .interpolation(ImageSampling.needsFiltering(
                                bitmapSize: CGSize(width: image.width, height: image.height),
                                sourceSize: sourceSize(for: image),
                                drawingSize: metrics.imageSize,
                                displayScale: displayScale
                            ) ? .high : .none)
                            .resizable()
                            .frame(width: metrics.imageSize.width, height: metrics.imageSize.height)
                            .clipped(antialiased: false)

                        if isSelectingAIRegion, let metadata = model.metadata {
                            AIRegionPicker(width: metadata.width, height: metadata.height) { aiRegion = $0 }
                                .frame(width: metrics.imageSize.width, height: metrics.imageSize.height)
                        }
                        if (showStretchControls || stretchPanelPresenter.isPresented), aiDraft != nil,
                           !aiFullPreview, aiShowOutline, let metadata = model.metadata {
                            let r = aiRegion ?? AIRegion.center(width: metadata.width, height: metadata.height)
                            let sx = metrics.imageSize.width / CGFloat(max(1, metadata.width))
                            let sy = metrics.imageSize.height / CGFloat(max(1, metadata.height))
                            Rectangle().stroke(.yellow, lineWidth: 1)
                                .frame(width: CGFloat(r.width) * sx, height: CGFloat(r.height) * sy)
                                .offset(x: CGFloat(r.x) * sx, y: CGFloat(r.y) * sy)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                        if let analysis = starAnalysisModel, showSensorTilt {
                            StarAnalysisOverlayView(
                                model: analysis,
                                sourceSize: sourceSize(for: image),
                                layer: .tiltGrid,
                                showsMeasuredStars: showMeasuredStars,
                                showsSensorTilt: showSensorTilt,
                                showsParallelogramTilt: showParallelogramTilt,
                                showsTriangleTilt: showTriangleTilt
                            )
                            .frame(width: metrics.imageSize.width, height: metrics.imageSize.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }

                        if let solution = solvedSolution, hasVisibleOverlays {
                            SolveOverlayView(
                                solution: solution,
                                sourceSize: sourceSize(for: image),
                                showsDeepSky: showDeepSky,
                                showsNamedStars: showNamedStars,
                                showsTransients: showTransients,
                                showsHistoricalTransients: showHistoricalTransients,
                                showsMinorBodies: showMinorBodies,
                                showsCoordinateGrid: showCoordinateGrid,
                                showsCatalogOutlines: showCatalogOutlines,
                                showsObjectLabels: showObjectLabels,
                                showsDetectedStars: showDetectedStars,
                                showsFieldStars: showFieldStars,
                                showsFieldCenter: showFieldCenter,
                                hiddenDeepSkyCatalogs: hiddenDeepSkyCatalogs,
                                rankedObjects: model.rankedSolveObjects,
                                labelViewport: CGRect(
                                    x: effectiveOrigin.x - metrics.imageOrigin.x,
                                    y: effectiveOrigin.y - metrics.imageOrigin.y,
                                    width: geometry.size.width,
                                    height: geometry.size.height
                                )
                            )
                            .frame(width: metrics.imageSize.width, height: metrics.imageSize.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }

                        if let analysis = starAnalysisModel,
                            showMeasuredStars || showParallelogramTilt || showTriangleTilt {
                            StarAnalysisOverlayView(
                                model: analysis,
                                sourceSize: sourceSize(for: image),
                                layer: .markers,
                                showsMeasuredStars: showMeasuredStars,
                                showsSensorTilt: showSensorTilt,
                                showsParallelogramTilt: showParallelogramTilt,
                                showsTriangleTilt: showTriangleTilt
                            )
                            .frame(width: metrics.imageSize.width, height: metrics.imageSize.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                    .frame(width: metrics.imageSize.width, height: metrics.imageSize.height)
                    .offset(
                        x: metrics.imageOrigin.x + scrollCorrection.width,
                        y: metrics.imageOrigin.y + scrollCorrection.height
                    )
                }
                .frame(width: metrics.canvasSize.width, height: metrics.canvasSize.height)
            }
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: CGPoint.self) { geometry in
                geometry.visibleRect.origin
            } action: { _, newOrigin in
                visibleContentOrigin = newOrigin
                if let requestedContentOrigin,
                   ViewportMath.nearlyEqual(newOrigin, requestedContentOrigin) {
                    self.requestedContentOrigin = nil
                }
            }
            .background(.black.opacity(0.94))
            .background {
                ViewportInputMonitor(
                    isEnabled: !isPickingSymmetryPoint && !showStretchControls && !isSelectingAIRegion,
                    onWheelZoom: { deltaY, location in
                        zoomWithWheel(
                            deltaY: deltaY,
                            at: location,
                            image: image,
                            viewport: geometry.size
                        )
                    },
                    onDragBegan: beginDragging,
                    onDragChanged: { translation in
                        dragViewport(
                            by: translation,
                            image: image,
                            viewport: geometry.size
                        )
                    },
                    onDragEnded: endDragging
                )
            }
            .simultaneousGesture(pinchGesture(for: image, viewport: geometry.size))
            .overlay(alignment: .bottomTrailing) {
                if showsLoadingIndicator {
                    ProgressView()
                        .controlSize(.small)
                        .padding(8)
                        .background(.regularMaterial, in: Circle())
                        .padding(12)
                        .accessibilityLabel("Loading full-resolution image")
                }
            }
            .overlay {
                if isPickingSymmetryPoint {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            SpatialTapGesture()
                                .onEnded { value in
                                    captureSymmetryPoint(
                                        at: value.location,
                                        image: image,
                                        viewport: geometry.size
                                    )
                                }
                        )
                }
            }
            .overlay(alignment: .bottom) {
                if isPickingSymmetryPoint {
                    HStack(spacing: 10) {
                        Label(
                            "Click the image to sample the GHS symmetry point",
                            systemImage: "eyedropper"
                        )
                        Button("Cancel") {
                            returnToStretchEditorAfterPicking()
                        }
                        .controlSize(.small)
                    }
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(14)
                }
            }
            .onAppear {
                viewportSize = geometry.size
                if isFitToWindow {
                    applyFitZoom(image: image, viewport: geometry.size)
                }
            }
            .onChange(of: geometry.size) { _, newSize in
                viewportSize = newSize
                if isFitToWindow {
                    applyFitZoom(image: image, viewport: newSize)
                }
            }
            .onChange(of: sourceSize(for: image)) { _, _ in
                if isFitToWindow {
                    applyFitZoom(image: image, viewport: geometry.size)
                }
            }
        }
    }

    private func pinchGesture(
        for image: CGImage,
        viewport: CGSize
    ) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchStartZoom == nil {
                    pinchStartZoom = zoom
                    pinchAnchor = makeZoomAnchor(
                        at: value.startLocation,
                        image: image,
                        viewport: viewport
                    )
                    isFitToWindow = false
                }
                guard let pinchAnchor else { return }
                let startZoom = pinchStartZoom ?? zoom
                applyZoom(
                    startZoom * Double(value.magnification),
                    around: pinchAnchor,
                    image: image,
                    viewport: viewport
                )
            }
            .onEnded { value in
                let anchor = pinchAnchor ?? makeZoomAnchor(
                    at: value.startLocation,
                    image: image,
                    viewport: viewport
                )
                let startZoom = pinchStartZoom ?? zoom
                applyZoom(
                    startZoom * Double(value.magnification),
                    around: anchor,
                    image: image,
                    viewport: viewport
                )
                pinchStartZoom = nil
                pinchAnchor = nil
            }
    }

    private func captureSymmetryPoint(
        at location: CGPoint,
        image: CGImage,
        viewport: CGSize
    ) {
        let metrics = canvasMetrics(for: image, viewport: viewport, zoom: zoom)
        let contentPoint = CGPoint(
            x: visibleContentOrigin.x + location.x,
            y: visibleContentOrigin.y + location.y
        )
        let normalizedPoint = CGPoint(
            x: (contentPoint.x - metrics.imageOrigin.x) / metrics.imageSize.width,
            y: (contentPoint.y - metrics.imageOrigin.y) / metrics.imageSize.height
        )
        guard (0...1).contains(normalizedPoint.x),
              (0...1).contains(normalizedPoint.y) else { return }

        let x = min(Int((normalizedPoint.x * CGFloat(image.width)).rounded(.down)), image.width - 1)
        let y = min(Int((normalizedPoint.y * CGFloat(image.height)).rounded(.down)), image.height - 1)
        guard let sample = ImagePixelSampler.normalizedLuminance(image: image, x: x, y: y) else {
            return
        }

        var configuration = stretchDraftStages[selectedStretchStageIndex]
        configuration.type = .ghs
        configuration.symmetryPoint = sample
        configuration.protectShadows = min(configuration.protectShadows, sample)
        configuration.protectHighlights = max(configuration.protectHighlights, sample)
        stretchDraftStages[selectedStretchStageIndex] = configuration
        returnToStretchEditorAfterPicking()
    }

    private func clampedZoom(_ value: Double) -> Double {
        min(max(value, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

    private func changeZoom(by factor: Double) {
        isFitToWindow = false
        guard let image = model.image ?? model.previewImage else {
            zoom = clampedZoom(zoom * factor)
            return
        }
        let viewportPoint = CGPoint(
            x: viewportSize.width / 2,
            y: viewportSize.height / 2
        )
        let anchor = makeZoomAnchor(
            at: viewportPoint,
            image: image,
            viewport: viewportSize
        )
        applyZoom(
            zoom * factor,
            around: anchor,
            image: image,
            viewport: viewportSize
        )
    }

    private func fitToWindow() {
        guard let image = model.image else { return }
        isFitToWindow = true
        applyFitZoom(image: image, viewport: viewportSize)
    }

    private func applyFitZoom(image: CGImage, viewport: CGSize) {
        guard viewport.width > 0, viewport.height > 0 else { return }
        let sourceSize = sourceSize(for: image)
        let horizontalScale = viewport.width / sourceSize.width
        let verticalScale = viewport.height / sourceSize.height
        zoom = clampedZoom(Double(min(horizontalScale, verticalScale)))
        scrollToOrigin()
    }

    private func makeZoomAnchor(
        at location: CGPoint,
        image: CGImage,
        viewport: CGSize
    ) -> ZoomAnchor {
        let viewportPoint = CGPoint(
            x: min(max(location.x, 0), viewport.width),
            y: min(max(location.y, 0), viewport.height)
        )
        let metrics = canvasMetrics(for: image, viewport: viewport, zoom: zoom)
        let contentOrigin = requestedContentOrigin ?? visibleContentOrigin
        return ZoomAnchor(
            viewportPoint: viewportPoint,
            imagePoint: CGPoint(
                x: (contentOrigin.x + viewportPoint.x - metrics.imageOrigin.x)
                    / metrics.imageSize.width,
                y: (contentOrigin.y + viewportPoint.y - metrics.imageOrigin.y)
                    / metrics.imageSize.height
            )
        )
    }

    private func applyZoom(
        _ requestedZoom: Double,
        around anchor: ZoomAnchor,
        image: CGImage,
        viewport: CGSize
    ) {
        let newZoom = clampedZoom(requestedZoom)
        let metrics = canvasMetrics(for: image, viewport: viewport, zoom: newZoom)
        let requestedOrigin = CGPoint(
            x: metrics.imageOrigin.x
                + anchor.imagePoint.x * metrics.imageSize.width
                - anchor.viewportPoint.x,
            y: metrics.imageOrigin.y
                + anchor.imagePoint.y * metrics.imageSize.height
                - anchor.viewportPoint.y
        )
        let origin = ViewportMath.clampedOrigin(
            requestedOrigin,
            canvasSize: metrics.canvasSize,
            viewportSize: viewport
        )
        requestedContentOrigin = ViewportMath.nearlyEqual(origin, visibleContentOrigin)
            ? nil
            : origin
        zoom = newZoom
        scrollPosition.scrollTo(point: origin)
    }

    private func scrollToOrigin() {
        requestedContentOrigin = ViewportMath.nearlyEqual(visibleContentOrigin, .zero)
            ? nil
            : .zero
        scrollPosition.scrollTo(point: .zero)
    }

    private func zoomWithWheel(
        deltaY: CGFloat,
        at location: CGPoint,
        image: CGImage,
        viewport: CGSize
    ) {
        guard abs(deltaY) > .ulpOfOne else { return }
        isFitToWindow = false
        let anchor = makeZoomAnchor(at: location, image: image, viewport: viewport)
        applyZoom(
            zoom * ViewportMath.wheelZoomFactor(deltaY: deltaY),
            around: anchor,
            image: image,
            viewport: viewport
        )
    }

    private func beginDragging() {
        dragStartOrigin = requestedContentOrigin ?? visibleContentOrigin
    }

    private func dragViewport(
        by translation: CGSize,
        image: CGImage,
        viewport: CGSize
    ) {
        guard let dragStartOrigin else { return }
        isFitToWindow = false
        let metrics = canvasMetrics(for: image, viewport: viewport, zoom: zoom)
        let origin = ViewportMath.pannedOrigin(
            from: dragStartOrigin,
            translation: translation,
            canvasSize: metrics.canvasSize,
            viewportSize: viewport
        )
        requestedContentOrigin = ViewportMath.nearlyEqual(origin, visibleContentOrigin)
            ? nil
            : origin
        scrollPosition.scrollTo(point: origin)
    }

    private func endDragging() {
        dragStartOrigin = nil
    }

    private func canvasMetrics(
        for image: CGImage,
        viewport: CGSize,
        zoom: Double
    ) -> CanvasMetrics {
        let imageSize = displayedSize(for: image, zoom: zoom)
        let canvasSize = CGSize(
            width: max(imageSize.width, viewport.width),
            height: max(imageSize.height, viewport.height)
        )
        return CanvasMetrics(
            imageSize: imageSize,
            canvasSize: canvasSize,
            imageOrigin: CGPoint(
                x: pixelAlignedOrigin((canvasSize.width - imageSize.width) / 2),
                y: pixelAlignedOrigin((canvasSize.height - imageSize.height) / 2)
            )
        )
    }

    private func displayedSize(for image: CGImage, zoom: Double) -> CGSize {
        let sourceSize = sourceSize(for: image)
        return CGSize(
            width: pixelAlignedLength(sourceSize.width * zoom),
            height: pixelAlignedLength(sourceSize.height * zoom)
        )
    }

    private var isSelectingAIRegion: Bool {
        stretchPanelPresenter.isPresented && aiDraft != nil && !aiFullPreview
    }

    private func sourceSize(for image: CGImage) -> CGSize {
        guard let metadata = model.metadata, metadata.width > 0, metadata.height > 0 else {
            return CGSize(width: image.width, height: image.height)
        }
        return CGSize(width: metadata.width, height: metadata.height)
    }

    private func pixelAlignedLength(_ value: CGFloat) -> CGFloat {
        (value * displayScale).rounded() / displayScale
    }

    private func pixelAlignedOrigin(_ value: CGFloat) -> CGFloat {
        (value * displayScale).rounded(.down) / displayScale
    }

    private var isSolving: Bool {
        if case .solving = model.solveState { return true }
        return false
    }

    private var solvedSolution: SolveResult? {
        if case .solved(let solution) = model.solveState { return solution }
        return nil
    }

    private var isAnalyzingStars: Bool {
        if case .analyzing = model.starAnalysisState { return true }
        return false
    }

    private var starAnalysisModel: StarAnalysisOverlayModel? {
        model.starAnalysisState.overlayModel
    }

    private var supportsStarAnalysis: Bool {
        ImageCollection.isStackableImage(model.url)
    }

    /// Visible star-analysis layers, respecting per-diagram availability.
    private var hasVisibleStarAnalysisOverlays: Bool {
        guard let analysis = starAnalysisModel else { return false }
        return showMeasuredStars || showSensorTilt
            || (showParallelogramTilt && analysis.tiltPerimeter != nil)
            || (showTriangleTilt && analysis.triangleTilt != nil)
    }

    private var overlayCompositingAvailable: Bool {
        (solvedSolution != nil && hasVisibleOverlays)
            || hasVisibleStarAnalysisOverlays
    }

    private func startStarAnalysis() {
        guard model.image != nil, !isAnalyzingStars, supportsStarAnalysis else {
            NSSound.beep()
            return
        }
        showInspector = true
        model.analyzeStars()
    }

    private func overlayAvailable(_ key: String) -> Bool {
        solvedSolution?.overlayAvailability?[key] ?? (solvedSolution != nil)
    }

    private func overlayHelp(_ key: String) -> String {
        solvedSolution?.overlayUnavailableReasons?[key] ?? "Toggle this solve overlay"
    }

    private func overlayLabel(_ title: String, key: String) -> String {
        guard let count = solvedSolution?.overlayCounts?[key] else { return title }
        return "\(title) · \(count)"
    }

    private var availableDeepSkyCatalogs: [DeepSkyCatalog] {
        guard let solution = solvedSolution else { return [] }
        let present = Set(solution.objectPositions.compactMap(\.deepSkyCatalog))
        return DeepSkyCatalog.allCases.filter(present.contains)
    }

    private func deepSkyCatalogCount(_ catalog: DeepSkyCatalog) -> Int {
        solvedSolution?.objectPositions.lazy.filter { $0.deepSkyCatalog == catalog }.count ?? 0
    }

    private func catalogVisibility(_ catalog: DeepSkyCatalog) -> Binding<Bool> {
        Binding(
            get: { !hiddenDeepSkyCatalogs.contains(catalog) },
            set: { visible in
                if visible {
                    hiddenDeepSkyCatalogs.remove(catalog)
                } else {
                    hiddenDeepSkyCatalogs.insert(catalog)
                }
            }
        )
    }

    private var hasVisibleObjectLayer: Bool {
        showDeepSky || showNamedStars || showTransients || showMinorBodies
    }

    private var hasVisibleOverlays: Bool {
        hasVisibleObjectLayer
            || showDetectedStars
            || showFieldStars
            || showCoordinateGrid
            || showFieldCenter
    }

    private var hasCatalogOutlines: Bool {
        solvedSolution?.objectPositions.contains { !$0.outlines.isEmpty } == true
    }
}

private struct ViewportInputMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onWheelZoom: (CGFloat, CGPoint) -> Void
    let onDragBegan: () -> Void
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PassthroughView {
        let view = PassthroughView()
        context.coordinator.view = view
        context.coordinator.installMonitor()
        return view
    }

    func updateNSView(_ nsView: PassthroughView, context: Context) {
        context.coordinator.view = nsView
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onWheelZoom = onWheelZoom
        context.coordinator.onDragBegan = onDragBegan
        context.coordinator.onDragChanged = onDragChanged
        context.coordinator.onDragEnded = onDragEnded
    }

    static func dismantleNSView(_ nsView: PassthroughView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    final class PassthroughView: NSView {
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }

    @MainActor
    final class Coordinator {
        weak var view: PassthroughView?
        var isEnabled = true
        var onWheelZoom: (CGFloat, CGPoint) -> Void = { _, _ in }
        var onDragBegan: () -> Void = {}
        var onDragChanged: (CGSize) -> Void = { _ in }
        var onDragEnded: () -> Void = {}

        private var monitor: Any?
        private var dragStart: CGPoint?

        func installMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
            ) { [weak self] event in
                self?.handle(event) ?? event
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
            dragStart = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard isEnabled, let view, event.window === view.window else {
                if event.type == .leftMouseUp, dragStart != nil {
                    dragStart = nil
                    onDragEnded()
                }
                return event
            }

            let location = view.convert(event.locationInWindow, from: nil)
            switch event.type {
            case .scrollWheel:
                guard view.bounds.contains(location), !event.hasPreciseScrollingDeltas else {
                    return event
                }
                onWheelZoom(event.scrollingDeltaY, location)
                return nil
            case .leftMouseDown:
                guard view.bounds.contains(location), !isOverScroller(event, in: view) else {
                    return event
                }
                dragStart = location
                onDragBegan()
                return nil
            case .leftMouseDragged:
                guard let dragStart else { return event }
                onDragChanged(
                    CGSize(
                        width: location.x - dragStart.x,
                        height: location.y - dragStart.y
                    )
                )
                return nil
            case .leftMouseUp:
                guard dragStart != nil else { return event }
                dragStart = nil
                onDragEnded()
                return nil
            default:
                return event
            }
        }

        private func isOverScroller(_ event: NSEvent, in view: NSView) -> Bool {
            var hitView = view.window?.contentView?.hitTest(event.locationInWindow)
            while let current = hitView {
                if current is NSScroller { return true }
                hitView = current.superview
            }
            return false
        }
    }
}

private struct ExportImageView: View {
    let image: CGImage
    let solution: SolveResult?
    let starAnalysis: StarAnalysisOverlayModel?
    let showsMeasuredStars: Bool
    let showsSensorTilt: Bool
    let showsParallelogramTilt: Bool
    let showsTriangleTilt: Bool
    let sourceSize: CGSize
    let showsDeepSky: Bool
    let showsNamedStars: Bool
    let showsTransients: Bool
    let showsHistoricalTransients: Bool
    let showsMinorBodies: Bool
    let showsCoordinateGrid: Bool
    let showsCatalogOutlines: Bool
    let showsObjectLabels: Bool
    let showsDetectedStars: Bool
    let showsFieldStars: Bool
    let showsFieldCenter: Bool
    let hiddenDeepSkyCatalogs: Set<DeepSkyCatalog>

    var body: some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .frame(width: sourceSize.width, height: sourceSize.height)

            if let starAnalysis, showsSensorTilt {
                StarAnalysisOverlayView(
                    model: starAnalysis,
                    sourceSize: sourceSize,
                    layer: .tiltGrid,
                    showsMeasuredStars: showsMeasuredStars,
                    showsSensorTilt: showsSensorTilt,
                    showsParallelogramTilt: showsParallelogramTilt,
                    showsTriangleTilt: showsTriangleTilt,
                    rendersAsynchronously: false
                )
                .frame(width: sourceSize.width, height: sourceSize.height)
            }

            if let solution {
                SolveOverlayView(
                    solution: solution,
                    sourceSize: sourceSize,
                    showsDeepSky: showsDeepSky,
                    showsNamedStars: showsNamedStars,
                    showsTransients: showsTransients,
                    showsHistoricalTransients: showsHistoricalTransients,
                    showsMinorBodies: showsMinorBodies,
                    showsCoordinateGrid: showsCoordinateGrid,
                    showsCatalogOutlines: showsCatalogOutlines,
                    showsObjectLabels: showsObjectLabels,
                    showsDetectedStars: showsDetectedStars,
                    showsFieldStars: showsFieldStars,
                    showsFieldCenter: showsFieldCenter,
                    hiddenDeepSkyCatalogs: hiddenDeepSkyCatalogs,
                    rendersAsynchronously: false
                )
            }

            if let starAnalysis,
                showsMeasuredStars || showsParallelogramTilt || showsTriangleTilt {
                StarAnalysisOverlayView(
                    model: starAnalysis,
                    sourceSize: sourceSize,
                    layer: .markers,
                    showsMeasuredStars: showsMeasuredStars,
                    showsSensorTilt: showsSensorTilt,
                    showsParallelogramTilt: showsParallelogramTilt,
                    showsTriangleTilt: showsTriangleTilt,
                    rendersAsynchronously: false
                )
                .frame(width: sourceSize.width, height: sourceSize.height)
            }
        }
        .frame(width: sourceSize.width, height: sourceSize.height)
    }
}

/// Occupied display points for one frame of the interactive overlay.
final class SolveLabelLayout {
    private static let stripHeight: CGFloat = 32
    private var strips: [Int: [CGRect]] = [:]
    let viewport: CGRect

    init(viewport: CGRect) {
        self.viewport = viewport
    }

    static func ranked(_ objects: [SolveObjectPoint]) -> [SolveObjectPoint] {
        func score(_ object: SolveObjectPoint) -> Double {
            if let prominence = object.prominence, prominence.isFinite { return prominence }
            return object.commonName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 0.05
        }
        // Swift's stable sort keeps the source order for exact ties.
        return objects.sorted { left, right in
            let leftScore = score(left), rightScore = score(right)
            return leftScore == rightScore ? left.semiMajorPixels > right.semiMajorPixels : leftScore > rightScore
        }
    }

    func reserveMarker(at center: CGPoint) -> Bool {
        guard viewport.contains(center),
              !intersects(CGRect(x: center.x - 24, y: center.y - 16, width: 48, height: 32))
        else { return false }
        reserve(CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12))
        return true
    }

    func placeLabel(size: CGSize, at origin: CGPoint, alternateTrailingX: CGFloat? = nil) -> CGPoint? {
        func place(_ point: CGPoint) -> CGPoint? {
            let bounds = CGRect(origin: point, size: size).insetBy(dx: -4, dy: -6)
            guard viewport.contains(bounds), !intersects(bounds) else { return nil }
            reserve(bounds)
            return point
        }
        if let point = place(origin) { return point }
        return alternateTrailingX.flatMap { place(CGPoint(x: $0 - size.width, y: origin.y)) }
    }

    private func stripIndices(for bounds: CGRect) -> ClosedRange<Int> {
        Int(floor(bounds.minY / Self.stripHeight))...Int(floor(bounds.maxY / Self.stripHeight))
    }

    private func intersects(_ bounds: CGRect) -> Bool {
        stripIndices(for: bounds).contains { index in
            strips[index]?.contains { other in
                bounds.minX < other.maxX && bounds.maxX > other.minX
                    && bounds.minY < other.maxY && bounds.maxY > other.minY
            } == true
        }
    }

    private func reserve(_ bounds: CGRect) {
        for index in stripIndices(for: bounds) {
            strips[index, default: []].append(bounds)
        }
    }
}

private struct SolveOverlayView: View {
    private enum Style {
        static let namedStar = Color(red: 1, green: 212.0 / 255.0, blue: 121.0 / 255.0)
        static let identifiedStar = Color(red: 183.0 / 255.0, green: 166.0 / 255.0, blue: 1)
        static let transient = Color(red: 1, green: 123.0 / 255.0, blue: 224.0 / 255.0)
        static let comet = Color(red: 123.0 / 255.0, green: 1, blue: 208.0 / 255.0)
        static let asteroid = Color(red: 1, green: 179.0 / 255.0, blue: 107.0 / 255.0)
        static let fieldStar = Color(red: 238.0 / 255.0, green: 247.0 / 255.0, blue: 1)
        static let grid = Color(red: 125.0 / 255.0, green: 219.0 / 255.0, blue: 232.0 / 255.0)
        static let gridLabel = Color(red: 185.0 / 255.0, green: 243.0 / 255.0, blue: 247.0 / 255.0)
        static let center = Color(red: 242.0 / 255.0, green: 198.0 / 255.0, blue: 109.0 / 255.0)
        static let labelHalo = Color.black.opacity(0.88)
        static let markerStrokeWidth: CGFloat = 0.7
        static let movingMarkerStrokeWidth: CGFloat = 0.95
        static let gridStrokeWidth: CGFloat = 0.65
        static let fieldStarStrokeWidth: CGFloat = 0.65
        static let centerStrokeWidth: CGFloat = 0.75
        static let markerOpacity = 0.88
        static let fieldStarOpacity = 0.78
        static let density = 0.6
        static let minimumRankedObjects = 4
    }

    private struct PlacedLabel {
        let x: CGFloat
        let y: CGFloat
        let halfWidth: CGFloat
    }

    private enum GridAxis {
        case rightAscension
        case declination
    }

    private struct GridCurve {
        let points: [CGPoint?]
        let label: String
        let axis: GridAxis
    }

    let solution: SolveResult
    let sourceSize: CGSize
    let showsDeepSky: Bool
    let showsNamedStars: Bool
    let showsTransients: Bool
    let showsHistoricalTransients: Bool
    let showsMinorBodies: Bool
    let showsCoordinateGrid: Bool
    let showsCatalogOutlines: Bool
    let showsObjectLabels: Bool
    let showsDetectedStars: Bool
    let showsFieldStars: Bool
    let showsFieldCenter: Bool
    let hiddenDeepSkyCatalogs: Set<DeepSkyCatalog>
    var rankedObjects: [SolveObjectPoint] = []
    var labelViewport: CGRect? = nil
    var rendersAsynchronously = true

    var body: some View {
        Canvas(rendersAsynchronously: rendersAsynchronously) { context, size in
            guard sourceSize.width > 0, sourceSize.height > 0, size.width > 0, size.height > 0 else { return }
            let scaleX = size.width / sourceSize.width
            let scaleY = size.height / sourceSize.height
            let markerScale = (scaleX + scaleY) / 2
            let sourceFontSize = max(sourceSize.width / 75, 14)
            let layout = labelViewport.map {
                SolveLabelLayout(viewport: $0.intersection(CGRect(origin: .zero, size: size)))
            }
            if layout?.viewport.isEmpty == true { return }
            let fontSize: CGFloat = layout == nil ? sourceFontSize * markerScale : 13

            if showsCoordinateGrid {
                drawCoordinateGrid(
                    scaleX: scaleX,
                    scaleY: scaleY,
                    markerScale: markerScale,
                    canvasSize: size,
                    layout: layout,
                    context: &context
                )
            }

            let visibleObjects = (layout == nil ? solution.objectPositions : rankedObjects).filter(objectIsVisible)
            if !visibleObjects.isEmpty {
                var encompassing: [SolveObjectPoint] = []
                var inFrame: [SolveObjectPoint] = []
                for object in visibleObjects {
                    if encompassesFrame(object, width: sourceSize.width, height: sourceSize.height) {
                        encompassing.append(object)
                    } else {
                        inFrame.append(object)
                    }
                }
                let rendered = layout == nil ? exportObjects(inFrame) : inFrame
                var placedLabels: [PlacedLabel] = []

                for object in rendered {
                    let color = objectColor(object)
                    let center = CGPoint(
                        x: CGFloat(object.x) * scaleX,
                        y: CGFloat(object.y) * scaleY
                    )
                    let minimumRadius = layout == nil ? sourceFontSize : 0
                    let sourceMajorRadius = max(CGFloat(object.semiMajorPixels), minimumRadius)
                    let sourceMinorRadius = object.angleDegrees == nil
                        ? sourceMajorRadius
                        : max(CGFloat(object.semiMinorPixels), minimumRadius)
                    let namedStar = object.kind == "star" || object.kind == "double-star"
                        || (layout != nil && object.kind == "identified-star")
                    let movingBody = object.kind == "comet" || object.kind == "asteroid"
                    let transient = object.kind == "transient"
                    let drawsOutline = showsCatalogOutlines && !object.outlines.isEmpty
                        && !namedStar && !movingBody && !transient
                    var radiusX = sourceMajorRadius * scaleX
                    var radiusY = (movingBody || transient ? sourceMajorRadius : sourceMinorRadius) * scaleY
                    if let layout, !drawsOutline, max(radiusX, radiusY) <= 6 {
                        guard layout.reserveMarker(at: center) else { continue }
                        radiusX = 5
                        radiusY = 5
                    }

                    if namedStar {
                        let radius = radiusX
                        var marker = Path()
                        marker.move(to: CGPoint(x: center.x - radius, y: center.y))
                        marker.addLine(to: CGPoint(x: center.x - radius / 3, y: center.y))
                        marker.move(to: CGPoint(x: center.x + radius / 3, y: center.y))
                        marker.addLine(to: CGPoint(x: center.x + radius, y: center.y))
                        markerStroke(marker, color: color, context: &context)
                    } else if movingBody || transient {
                        let horizontalRadius = radiusX
                        let verticalRadius = radiusY
                        var marker = Path()
                        marker.move(to: CGPoint(x: center.x, y: center.y - verticalRadius))
                        marker.addLine(to: CGPoint(x: center.x + horizontalRadius, y: center.y))
                        marker.addLine(to: CGPoint(x: center.x, y: center.y + verticalRadius))
                        marker.addLine(to: CGPoint(x: center.x - horizontalRadius, y: center.y))
                        marker.closeSubpath()
                        markerStroke(
                            marker,
                            color: color,
                            lineWidth: Style.movingMarkerStrokeWidth,
                            context: &context
                        )
                        if movingBody, let tail = movingBodyTail(
                            for: object,
                            center: center,
                            sourceRadius: horizontalRadius / scaleX,
                            scaleX: scaleX,
                            scaleY: scaleY
                        ) {
                            markerStroke(
                                tail,
                                color: color,
                                lineWidth: Style.movingMarkerStrokeWidth,
                                context: &context
                            )
                        }
                    } else if drawsOutline {
                        for outline in object.outlines {
                            for contour in outline.contours {
                                if let path = outlinePath(
                                    contour,
                                    scaleX: scaleX,
                                    scaleY: scaleY
                                ) {
                                    markerStroke(path, color: color, context: &context)
                                }
                            }
                        }
                    } else {
                        let majorRadius = radiusX
                        let minorRadius = radiusY
                        var marker = Path()
                        marker.addEllipse(in: CGRect(
                            x: -majorRadius,
                            y: -minorRadius,
                            width: majorRadius * 2,
                            height: minorRadius * 2
                        ))
                        let angle = CGFloat(object.angleDegrees ?? 0) * .pi / 180
                        let transform = CGAffineTransform(
                            translationX: center.x,
                            y: center.y
                        ).rotated(by: angle)
                        markerStroke(
                            marker.applying(transform),
                            color: color,
                            context: &context
                        )
                    }

                    if showsObjectLabels {
                        if let layout {
                            guard layout.viewport.contains(center) else { continue }
                            let offset = radiusX + 6
                            drawLabel(object.displayName, at: CGPoint(x: center.x + offset, y: center.y),
                                color: color, fontSize: fontSize, anchor: .leading, layout: layout,
                                alternateTrailingX: center.x - offset, context: &context)
                            continue
                        }
                        let labelPosition = placeLabel(
                            for: object,
                            center: center,
                            fontSize: fontSize,
                            markerScale: markerScale,
                            canvasSize: size,
                            placedLabels: &placedLabels
                        )
                        drawLabel(
                            object.displayName,
                            at: labelPosition,
                            color: color,
                            fontSize: fontSize,
                            context: &context
                        )
                    }
                }

                if showsObjectLabels, !encompassing.isEmpty {
                    let label = "Field within: "
                        + encompassing.map(\.displayName).joined(separator: " · ")
                    let area = layout?.viewport ?? CGRect(origin: .zero, size: size)
                    drawLabel(
                        label,
                        at: CGPoint(x: area.minX + fontSize, y: area.maxY - fontSize),
                        color: Color(red: 174.0 / 255.0, green: 232.0 / 255.0, blue: 1),
                        fontSize: fontSize,
                        anchor: .leading,
                        layout: layout,
                        context: &context
                    )
                }
            }

            if showsDetectedStars {
                var path = Path()
                for star in solution.detectedStarPositions {
                    let point = CGPoint(
                        x: CGFloat(star.x) * scaleX,
                        y: CGFloat(star.y) * scaleY
                    )
                    let radius = max(sourceSize.width / 1300, 2.5) * markerScale
                    path.move(to: CGPoint(x: point.x - radius, y: point.y))
                    path.addLine(to: CGPoint(x: point.x - radius / 3, y: point.y))
                    path.move(to: CGPoint(x: point.x + radius / 3, y: point.y))
                    path.addLine(to: CGPoint(x: point.x + radius, y: point.y))
                }
                markerStroke(path, color: Style.identifiedStar, context: &context)
            }

            if showsFieldStars {
                var path = Path()
                let radius = max(sourceSize.width / 1300, 2.5) * markerScale
                for star in solution.catalogStarPositions {
                    let point = CGPoint(
                        x: CGFloat(star.x) * scaleX,
                        y: CGFloat(star.y) * scaleY
                    )
                    path.addEllipse(in: markerRect(center: point, radius: radius))
                }
                context.stroke(
                    path,
                    with: .color(Style.fieldStar.opacity(Style.fieldStarOpacity)),
                    lineWidth: Style.fieldStarStrokeWidth
                )
            }

            if showsFieldCenter {
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = sourceFontSize * markerScale
                var path = Path()
                path.addEllipse(in: markerRect(center: center, radius: radius))
                path.move(to: CGPoint(x: center.x - radius * 1.7, y: center.y))
                path.addLine(to: CGPoint(x: center.x + radius * 1.7, y: center.y))
                path.move(to: CGPoint(x: center.x, y: center.y - radius * 1.7))
                path.addLine(to: CGPoint(x: center.x, y: center.y + radius * 1.7))
                context.stroke(
                    path,
                    with: .color(Style.center),
                    lineWidth: Style.centerStrokeWidth
                )
            }
        }
    }

    private func drawCoordinateGrid(
        scaleX: CGFloat,
        scaleY: CGFloat,
        markerScale: CGFloat,
        canvasSize: CGSize,
        layout: SolveLabelLayout?,
        context: inout GraphicsContext
    ) {
        let fontSize: CGFloat = layout == nil ? gridLabelFontSize() * markerScale : 12
        let area = layout?.viewport ?? CGRect(origin: .zero, size: canvasSize)
        for curve in coordinateGrid() {
            var path = Path()
            var penDown = false
            let visiblePoints = curve.points.compactMap { point -> CGPoint? in
                guard let point else {
                    penDown = false
                    return nil
                }
                let scaled = CGPoint(x: point.x * scaleX, y: point.y * scaleY)
                if penDown {
                    path.addLine(to: scaled)
                } else {
                    path.move(to: scaled)
                }
                penDown = true
                if layout != nil { return area.contains(scaled) ? scaled : nil }
                return point.x >= 4
                    && point.x <= sourceSize.width - 4
                    && point.y >= 4
                    && point.y <= sourceSize.height - 4
                    ? scaled
                    : nil
            }
            context.stroke(
                path,
                with: .color(Style.grid.opacity(0.72)),
                style: StrokeStyle(
                    lineWidth: Style.gridStrokeWidth,
                    dash: [7, 5]
                )
            )
            guard let first = visiblePoints.first else { continue }
            let anchor = visiblePoints.dropFirst().reduce(first) { best, candidate in
                switch curve.axis {
                case .rightAscension: candidate.y < best.y ? candidate : best
                case .declination: candidate.x < best.x ? candidate : best
                }
            }
            let padding = max(6, fontSize * 0.45)
            let estimatedWidth = CGFloat(curve.label.count) * fontSize * 0.7
            let point: CGPoint
            let textAnchor: UnitPoint
            switch curve.axis {
            case .rightAscension:
                point = CGPoint(
                    x: min(max(anchor.x, area.minX + padding + estimatedWidth / 2), area.maxX - padding - estimatedWidth / 2),
                    y: min(max(anchor.y + fontSize * 1.35, area.minY + padding + fontSize), area.maxY - padding)
                )
                textAnchor = .center
            case .declination:
                point = CGPoint(
                    x: min(max(anchor.x + padding, area.minX + padding), area.maxX - padding - estimatedWidth),
                    y: min(max(anchor.y - padding, area.minY + padding + fontSize), area.maxY - padding)
                )
                textAnchor = .leading
            }
            drawGridLabel(
                curve.label,
                at: point,
                fontSize: fontSize,
                anchor: textAnchor,
                layout: layout,
                context: &context
            )
        }
    }

    private func coordinateGrid() -> [GridCurve] {
        let width = Double(sourceSize.width)
        let height = Double(sourceSize.height)
        guard width > 0, height > 0 else { return [] }
        let centerRA = pixelToWorld(x: width / 2, y: height / 2).0
        var minimumRA = Double.infinity
        var maximumRA = -Double.infinity
        var minimumDec = Double.infinity
        var maximumDec = -Double.infinity
        for xIndex in 0...8 {
            for yIndex in 0...8 {
                let sky = pixelToWorld(
                    x: width * Double(xIndex) / 8,
                    y: height * Double(yIndex) / 8
                )
                let unwrappedRA = centerRA + modulo(sky.0 - centerRA + 540, 360) - 180
                minimumRA = min(minimumRA, unwrappedRA)
                maximumRA = max(maximumRA, unwrappedRA)
                minimumDec = min(minimumDec, sky.1)
                maximumDec = max(maximumDec, sky.1)
            }
        }
        guard minimumRA.isFinite, maximumRA.isFinite,
              minimumDec.isFinite, maximumDec.isFinite else { return [] }
        let cosineDec = max(abs(cos(solution.centerDecDegrees * .pi / 180)), 0.05)
        let span = max(
            maximumDec - minimumDec,
            (maximumRA - minimumRA) * cosineDec,
            solution.scaleArcsecPerPixel / 3_600
        )
        let decStep = niceGridStep(span / 5)
        let raStep = niceGridStep(span / cosineDec / 5)
        var curves: [GridCurve] = []

        var ra = floor(minimumRA / raStep) * raStep
        for _ in 0..<32 where ra <= maximumRA + raStep {
            curves.append(GridCurve(
                points: sampleGridCurve(
                    start: minimumDec - decStep,
                    end: maximumDec + decStep
                ) { dec in
                    worldToPixel(ra: modulo(ra, 360), dec: min(max(dec, -89.999_999), 89.999_999))
                },
                label: formatRA(modulo(ra, 360)),
                axis: .rightAscension
            ))
            ra += raStep
        }

        var dec = floor(minimumDec / decStep) * decStep
        for _ in 0..<32 where dec <= maximumDec + decStep && dec <= 90 {
            if dec >= -90 {
                curves.append(GridCurve(
                    points: sampleGridCurve(
                        start: minimumRA - raStep,
                        end: maximumRA + raStep
                    ) { ra in
                        worldToPixel(ra: modulo(ra, 360), dec: min(max(dec, -89.999_999), 89.999_999))
                    },
                    label: formatDeclination(dec),
                    axis: .declination
                ))
            }
            dec += decStep
        }
        return curves
    }

    private func sampleGridCurve(
        start: Double,
        end: Double,
        projection: (Double) -> CGPoint?
    ) -> [CGPoint?] {
        (0...96).map { index in
            let coordinate = start + (end - start) * Double(index) / 96
            guard let point = projection(coordinate), point.x.isFinite, point.y.isFinite else {
                return nil
            }
            let width = Double(sourceSize.width)
            let height = Double(sourceSize.height)
            guard Double(point.x) >= -4 * width,
                  Double(point.x) <= 5 * width,
                  Double(point.y) >= -4 * height,
                  Double(point.y) <= 5 * height else { return nil }
            return point
        }
    }

    private func pixelToWorld(x: Double, y: Double) -> (Double, Double) {
        let wcs = solution.wcs
        let dx = x - wcs.crpix[0]
        let dy = y - wcs.crpix[1]
        let xi = (wcs.cd[0][0] * dx + wcs.cd[0][1] * dy) * .pi / 180
        let eta = (wcs.cd[1][0] * dx + wcs.cd[1][1] * dy) * .pi / 180
        let ra0 = wcs.crval[0] * .pi / 180
        let dec0 = wcs.crval[1] * .pi / 180
        let rho = hypot(xi, eta)
        guard rho > 0 else { return (wcs.crval[0], wcs.crval[1]) }
        let c = atan(rho)
        let dec = asin(cos(c) * sin(dec0) + eta * sin(c) * cos(dec0) / rho)
        let ra = ra0 + atan2(
            xi * sin(c),
            rho * cos(dec0) * cos(c) - eta * sin(dec0) * sin(c)
        )
        return (modulo(ra * 180 / .pi, 360), dec * 180 / .pi)
    }

    private func worldToPixel(ra: Double, dec: Double) -> CGPoint? {
        let wcs = solution.wcs
        let ra0 = wcs.crval[0] * .pi / 180
        let dec0 = wcs.crval[1] * .pi / 180
        let ra = ra * .pi / 180
        let dec = dec * .pi / 180
        let deltaRA = ra - ra0
        let cosineC = sin(dec0) * sin(dec) + cos(dec0) * cos(dec) * cos(deltaRA)
        guard cosineC > 1e-9 else { return nil }
        let xi = cos(dec) * sin(deltaRA) / cosineC * 180 / .pi
        let eta = (cos(dec0) * sin(dec) - sin(dec0) * cos(dec) * cos(deltaRA))
            / cosineC * 180 / .pi
        let determinant = wcs.cd[0][0] * wcs.cd[1][1] - wcs.cd[0][1] * wcs.cd[1][0]
        guard determinant != 0 else { return nil }
        return CGPoint(
            x: wcs.crpix[0] + (wcs.cd[1][1] * xi - wcs.cd[0][1] * eta) / determinant,
            y: wcs.crpix[1] + (-wcs.cd[1][0] * xi + wcs.cd[0][0] * eta) / determinant
        )
    }

    private func gridLabelFontSize() -> CGFloat {
        max(min(max(sourceSize.width / 60, 18), sourceSize.width / 18), 6)
    }

    private func niceGridStep(_ target: Double) -> Double {
        let steps: [Double] = [
            1.0 / 3_600, 2.0 / 3_600, 5.0 / 3_600, 10.0 / 3_600,
            15.0 / 3_600, 30.0 / 3_600, 1.0 / 60, 2.0 / 60,
            5.0 / 60, 10.0 / 60, 15.0 / 60, 30.0 / 60,
            1, 2, 5, 10, 15, 30, 45, 90,
        ]
        return steps.first { $0 >= target } ?? 90
    }

    private func formatRA(_ ra: Double) -> String {
        let totalTenths = Int((modulo(ra, 360) / 15 * 36_000).rounded()) % 864_000
        let hours = totalTenths / 36_000
        let minutes = totalTenths % 36_000 / 600
        let seconds = totalTenths % 600
        return String(
            format: "RA %02dh%02dm%02d.%01ds",
            hours,
            minutes,
            seconds / 10,
            seconds % 10
        )
    }

    private func formatDeclination(_ dec: Double) -> String {
        let sign = dec < 0 ? "−" : "+"
        let totalTenths = Int((abs(dec) * 36_000).rounded())
        let degrees = totalTenths / 36_000
        let minutes = totalTenths % 36_000 / 600
        let seconds = totalTenths % 600
        return String(
            format: "Dec %@%02d°%02d′%02d.%01d″",
            sign,
            degrees,
            minutes,
            seconds / 10,
            seconds % 10
        )
    }

    private func modulo(_ value: Double, _ divisor: Double) -> Double {
        ((value.truncatingRemainder(dividingBy: divisor)) + divisor)
            .truncatingRemainder(dividingBy: divisor)
    }

    private func drawGridLabel(
        _ value: String,
        at point: CGPoint,
        fontSize: CGFloat,
        anchor: UnitPoint,
        layout: SolveLabelLayout?,
        context: inout GraphicsContext
    ) {
        let font = Font.system(size: fontSize, weight: .medium, design: .monospaced)
        var halo = context.resolve(Text(value).font(font))
        guard let point = labelPosition(halo, at: point, anchor: anchor, layout: layout) else { return }
        halo.shading = .color(Style.labelHalo)
        var foreground = halo
        foreground.shading = .color(Style.gridLabel)
        let radius = max(fontSize * 0.05, 0.5)
        for offset in [
            CGSize(width: -radius, height: 0),
            CGSize(width: radius, height: 0),
            CGSize(width: 0, height: -radius),
            CGSize(width: 0, height: radius),
        ] {
            context.draw(
                halo,
                at: CGPoint(x: point.x + offset.width, y: point.y + offset.height),
                anchor: anchor
            )
        }
        context.draw(foreground, at: point, anchor: anchor)
    }

    private func movingBodyTail(
        for object: SolveObjectPoint,
        center: CGPoint,
        sourceRadius: CGFloat,
        scaleX: CGFloat,
        scaleY: CGFloat
    ) -> Path? {
        guard let direction = object.directionImageAngleDegrees else { return nil }
        let physicalLength = object.motionArcsecPerHour.map {
            CGFloat($0 * 3 / solution.scaleArcsecPerPixel)
        }
        let vectorLength = physicalLength.map {
            min(max($0, sourceRadius * 3), sourceRadius * 9)
        }
        let defaultTipDistance: CGFloat = object.kind == "comet" ? 4 : 4.5
        let tipDistance = vectorLength.map { max(abs($0) / max(abs(sourceRadius), .ulpOfOne), 1.5) }
            ?? defaultTipDistance
        let radians = CGFloat(direction) * .pi / 180
        func point(along: CGFloat, offset: CGFloat = 0) -> CGPoint {
            CGPoint(
                x: center.x + (cos(radians) * sourceRadius * along - sin(radians) * sourceRadius * offset) * scaleX,
                y: center.y + (sin(radians) * sourceRadius * along + cos(radians) * sourceRadius * offset) * scaleY
            )
        }
        var path = Path()
        if object.kind == "comet" {
            let root = point(along: 1.15)
            let span = tipDistance - 1.15
            let shoulder = 1.15 + span * 0.75
            let flare = min(max(span * 0.18, 0.35), 0.85)
            let tip = point(along: tipDistance)
            path.move(to: root)
            path.addLine(to: tip)
            path.move(to: root)
            path.addLine(to: point(along: shoulder, offset: flare))
            path.move(to: root)
            path.addLine(to: point(along: shoulder, offset: -flare))
        } else {
            let root = point(along: 1.2)
            let span = tipDistance - 1.2
            let tip = point(along: tipDistance)
            let arrowRoot = 1.2 + span * 0.73
            let arrowWidth = min(max(span * 0.2, 0.45), 0.9)
            path.move(to: root)
            path.addLine(to: tip)
            path.move(to: point(along: arrowRoot, offset: arrowWidth))
            path.addLine(to: tip)
            path.addLine(to: point(along: arrowRoot, offset: -arrowWidth))
        }
        return path
    }

    private func objectIsVisible(_ object: SolveObjectPoint) -> Bool {
        switch object.kind {
        case "star", "double-star", "identified-star":
            return showsNamedStars
        case "transient":
            return showsTransients
                && (object.nearCapture != false || showsHistoricalTransients)
        case "comet", "asteroid":
            return showsMinorBodies
        default:
            guard showsDeepSky, let catalog = object.deepSkyCatalog else { return false }
            return !hiddenDeepSkyCatalogs.contains(catalog)
        }
    }

    private func objectColor(_ object: SolveObjectPoint) -> Color {
        switch object.kind {
        case "comet": Style.comet
        case "asteroid": Style.asteroid
        case "transient": Style.transient
        case "identified-star": Style.identifiedStar
        case "star", "double-star": Style.namedStar
        default: (object.deepSkyCatalog ?? .other).overlayColor
        }
    }

    private func encompassesFrame(
        _ object: SolveObjectPoint,
        width: CGFloat,
        height: CGFloat
    ) -> Bool {
        guard object.semiMajorPixels > 0 else { return false }
        let angle = CGFloat(object.angleDegrees ?? 0) * .pi / 180
        let cosine = cos(angle)
        let sine = sin(angle)
        let majorRadius = CGFloat(object.semiMajorPixels)
        let minorRadius = object.angleDegrees == nil
            ? majorRadius
            : max(CGFloat(object.semiMinorPixels), 1)
        let corners = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: width, y: 0),
            CGPoint(x: width, y: height),
            CGPoint(x: 0, y: height),
        ]
        return corners.allSatisfy { corner in
            let dx = corner.x - CGFloat(object.x)
            let dy = corner.y - CGFloat(object.y)
            let u = (dx * cosine + dy * sine) / majorRadius
            let v = (-dx * sine + dy * cosine) / minorRadius
            return u * u + v * v <= 1
        }
    }

    private func exportObjects(_ objects: [SolveObjectPoint]) -> [SolveObjectPoint] {
        let rankable = objects.filter { $0.prominence?.isFinite == true }
            .sorted { ($0.prominence ?? 0) > ($1.prominence ?? 0) }
        let unrankable = objects.filter { $0.prominence?.isFinite != true }
        let minimum = min(rankable.count, Style.minimumRankedObjects)
        let budget = max(minimum, Int((Double(minimum) + Double(rankable.count - minimum) * Style.density).rounded()))
        return unrankable + Array(rankable.prefix(budget))
    }

    private func placeLabel(
        for object: SolveObjectPoint,
        center: CGPoint,
        fontSize: CGFloat,
        markerScale: CGFloat,
        canvasSize: CGSize,
        placedLabels: inout [PlacedLabel]
    ) -> CGPoint {
        let estimatedHalfWidth = CGFloat(object.displayName.count) * fontSize * 0.275
        let maximumHalfWidth = max(0, canvasSize.width / 2 - fontSize * 0.25)
        let halfWidth = min(estimatedHalfWidth, maximumHalfWidth)
        let x = halfWidth >= maximumHalfWidth
            ? canvasSize.width / 2
            : min(
                max(center.x, halfWidth + fontSize * 0.25),
                canvasSize.width - halfWidth - fontSize * 0.25
            )
        let radius = max(CGFloat(object.semiMinorPixels) * markerScale, fontSize)
        var y = center.y - radius - fontSize * 0.5
        for _ in 0..<6 {
            let collision = placedLabels.contains { placed in
                abs(placed.y - y) < fontSize * 1.3
                    && abs(placed.x - x) < placed.halfWidth + halfWidth
            }
            if !collision { break }
            y -= fontSize * 1.4
        }
        y = min(max(y, fontSize * 1.1), canvasSize.height - fontSize * 0.35)
        placedLabels.append(PlacedLabel(x: x, y: y, halfWidth: halfWidth))
        return CGPoint(x: x, y: y)
    }

    private func drawLabel(
        _ value: String,
        at point: CGPoint,
        color: Color,
        fontSize: CGFloat,
        anchor: UnitPoint = .center,
        layout: SolveLabelLayout? = nil,
        alternateTrailingX: CGFloat? = nil,
        context: inout GraphicsContext
    ) {
        let font = Font.system(size: fontSize, weight: .regular)
        var halo = context.resolve(Text(value).font(font))
        guard let point = labelPosition(halo, at: point, anchor: anchor, layout: layout,
                                      alternateTrailingX: alternateTrailingX) else { return }
        let radius = max(fontSize * 0.05, 0.5)
        halo.shading = .color(Style.labelHalo)
        var foreground = halo
        foreground.shading = .color(color)
        for offset in [
            CGSize(width: -radius, height: 0),
            CGSize(width: radius, height: 0),
            CGSize(width: 0, height: -radius),
            CGSize(width: 0, height: radius),
            CGSize(width: -radius, height: -radius),
            CGSize(width: radius, height: -radius),
            CGSize(width: -radius, height: radius),
            CGSize(width: radius, height: radius),
        ] {
            context.draw(
                halo,
                at: CGPoint(x: point.x + offset.width, y: point.y + offset.height),
                anchor: anchor
            )
        }
        context.draw(foreground, at: point, anchor: anchor)
    }

    private func labelPosition(
        _ text: GraphicsContext.ResolvedText,
        at point: CGPoint,
        anchor: UnitPoint,
        layout: SolveLabelLayout?,
        alternateTrailingX: CGFloat? = nil
    ) -> CGPoint? {
        guard let layout else { return point }
        let size = text.measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        let dx = size.width * anchor.x
        let dy = size.height * anchor.y
        let origin = CGPoint(x: point.x - dx, y: point.y - dy)
        return layout.placeLabel(size: size, at: origin, alternateTrailingX: alternateTrailingX)
            .map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    }

    private func markerRect(center: CGPoint, radius: CGFloat) -> CGRect {
        CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
    }

    private func outlinePath(
        _ contour: SolveObjectContour,
        scaleX: CGFloat,
        scaleY: CGFloat
    ) -> Path? {
        let points = contour.points.compactMap { coordinates -> CGPoint? in
            guard coordinates.count == 2,
                  coordinates[0].isFinite,
                  coordinates[1].isFinite else { return nil }
            return CGPoint(
                x: CGFloat(coordinates[0]) * scaleX,
                y: CGFloat(coordinates[1]) * scaleY
            )
        }
        let minimumPointCount = contour.closed ? 3 : 2
        guard points.count >= minimumPointCount, let first = points.first else { return nil }
        var path = Path()
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        if contour.closed {
            path.closeSubpath()
        }
        return path
    }

    private func markerStroke(
        _ path: Path,
        color: Color,
        lineWidth: CGFloat = Style.markerStrokeWidth,
        context: inout GraphicsContext
    ) {
        context.stroke(
            path,
            with: .color(color.opacity(Style.markerOpacity)),
            lineWidth: lineWidth
        )
    }
}

enum HistogramPlotScale {
    static func ceiling(for channels: [[UInt64]]) -> Double {
        let interior = channels.flatMap { bins -> ArraySlice<UInt64> in
            guard bins.count > 2 else { return bins[...] }
            return bins.dropFirst().dropLast()
        }
        let nonzeroInterior = interior.filter { $0 > 0 }.sorted()
        let nonzeroAll = channels.flatMap { $0 }.filter { $0 > 0 }.sorted()
        let candidates = nonzeroInterior.isEmpty ? nonzeroAll : nonzeroInterior
        guard !candidates.isEmpty else { return 0 }

        // Clipped black/white pixels and hot bins can be orders of magnitude
        // taller than the useful distribution. Scale to the 98th percentile
        // of populated interior bins and clamp taller columns at the top.
        let index = Int(
            (Double(candidates.count - 1) * 0.98).rounded(.down)
        )
        return Double(candidates[index])
    }

    static func normalizedHeight(count: UInt64, ceiling: Double) -> Double {
        guard ceiling > 0 else { return 0 }
        return min(Double(count) / ceiling, 1)
    }
}

private struct ImageHistogramView: View {
    let histogram: ImageHistogram
    let isMonochrome: Bool

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }

            var grid = Path()
            for fraction in [CGFloat(0.25), 0.5, 0.75] {
                let x = size.width * fraction
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(
                grid,
                with: .color(.white.opacity(0.09)),
                lineWidth: 1
            )

            let channels = isMonochrome
                ? [(histogram.red, Color.white)]
                : [
                    (histogram.red, Color.red),
                    (histogram.green, Color.green),
                    (histogram.blue, Color.blue),
                ]
            let ceiling = HistogramPlotScale.ceiling(
                for: channels.map(\.0)
            )
            guard ceiling > 0 else { return }

            context.blendMode = .plusLighter
            for (bins, color) in channels {
                draw(
                    bins: bins,
                    color: color,
                    ceiling: ceiling,
                    size: size,
                    context: &context
                )
            }
        }
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        }
        .accessibilityElement()
        .accessibilityLabel(isMonochrome ? "Luminance histogram" : "RGB histogram")
    }

    private func draw(
        bins: [UInt64],
        color: Color,
        ceiling: Double,
        size: CGSize,
        context: inout GraphicsContext
    ) {
        guard bins.count > 1 else { return }

        var curve = Path()
        for (index, count) in bins.enumerated() {
            let x = CGFloat(index) / CGFloat(bins.count - 1) * size.width
            let height = CGFloat(
                HistogramPlotScale.normalizedHeight(
                    count: count,
                    ceiling: ceiling
                )
            ) * size.height
            let point = CGPoint(x: x, y: size.height - height)
            if index == 0 {
                curve.move(to: point)
            } else {
                curve.addLine(to: point)
            }
        }

        var area = curve
        area.addLine(to: CGPoint(x: size.width, y: size.height))
        area.addLine(to: CGPoint(x: 0, y: size.height))
        area.closeSubpath()
        context.fill(area, with: .color(color.opacity(isMonochrome ? 0.3 : 0.2)))
        context.stroke(curve, with: .color(color.opacity(0.9)), lineWidth: 1)
    }
}

private struct LabeledHistogramView: View {
    let title: String
    let axisTitle: String
    let histogram: ImageHistogram
    let isMonochrome: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.medium))

            ImageHistogramView(
                histogram: histogram,
                isMonochrome: isMonochrome
            )
            .frame(height: 88)

            HStack {
                Text(levelLabel(histogram.lowerBound))
                Spacer()
                Text(axisTitle)
                Spacer()
                Text(levelLabel(histogram.upperBound))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func levelLabel(_ value: Double) -> String {
        if value.rounded() == value {
            return Int(value).formatted()
        }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }
}

enum ImagePixelSampler {
    static func normalizedLuminance(
        image: CGImage,
        x: Int,
        y: Int,
        radius: Int = 1
    ) -> Double? {
        guard radius >= 0,
              image.bitsPerComponent == 8,
              image.bitsPerPixel == 32,
              image.alphaInfo == .last || image.alphaInfo == .premultipliedLast,
              (0..<image.width).contains(x),
              (0..<image.height).contains(y) else { return nil }

        let left = x - min(x, radius)
        let right = x + min(image.width - 1 - x, radius)
        let top = y - min(y, radius)
        let bottom = y + min(image.height - 1 - y, radius)
        let width = right - left + 1
        let height = bottom - top + 1
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        // Read the sample region without asking the provider to copy the full mosaic.
        guard let cropped = image.cropping(to: CGRect(x: left, y: top, width: width, height: height)),
              let space = image.colorSpace,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))

        var samples: [Double] = []
        for row in 0..<height {
            for column in 0..<width {
                let offset = row * context.bytesPerRow + column * 4
                let alpha = bytes[offset + 3]
                let scale = image.alphaInfo == .last && alpha > 0 ? Double(alpha) : 255
                let red = min(1, Double(bytes[offset]) / scale)
                let green = min(1, Double(bytes[offset + 1]) / scale)
                let blue = min(1, Double(bytes[offset + 2]) / scale)
                samples.append(0.2126 * red + 0.7152 * green + 0.0722 * blue)
            }
        }
        guard !samples.isEmpty else { return nil }
        samples.sort()
        return samples[samples.count / 2]
    }
}

struct ImageHeaderEntry: Identifiable, Equatable {
    let key: String
    let value: String

    var id: String { key }
}

enum ImageHeaderTools {
    static func entries(
        from headers: [String: JSONValue],
        matching query: String
    ) -> [ImageHeaderEntry] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return headers
            .map { ImageHeaderEntry(key: $0.key, value: $0.value.description) }
            .filter { entry in
                normalizedQuery.isEmpty
                    || entry.key.localizedCaseInsensitiveContains(normalizedQuery)
                    || entry.value.localizedCaseInsensitiveContains(normalizedQuery)
            }
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
    }

    static func copyText(for entries: [ImageHeaderEntry]) -> String {
        entries.map { "\($0.key) = \($0.value)" }.joined(separator: "\n")
    }
}

private struct InspectorView: View {
    @ObservedObject var model: ImageDocumentModel
    let onSolve: () -> Void
    let onAnalyze: () -> Void
    let onExportWCS: (SolveResult) -> Void
    @State private var headerQuery = ""

    var body: some View {
        Form {
            if model.frameProbe?.role == CalibrationFrameRole.flat {
                Section("Flat inspection") { FlatInspectionDetails(model: model).id(model.url) }
            }
            if let metadata = model.metadata {
                Section("Image") {
                    LabeledContent("Dimensions", value: "\(metadata.width) × \(metadata.height)")
                    LabeledContent("Format", value: metadata.format)
                    LabeledContent("Encoding", value: metadata.colorKind)
                    if model.supportsAstronomyProcessing {
                        LabeledContent(
                            "Stretch",
                            value: model.stretchHistory.appliedStages.count == 1
                                ? model.stretchConfiguration.type.title
                                : "\(model.stretchHistory.appliedStages.count) stages · \(model.stretchConfiguration.type.title)"
                        )
                        if model.supportsColorStretch {
                            LabeledContent(
                                "Color handling",
                                value: model.stretchConfiguration.colorStrategy.title
                            )
                        }
                        LabeledContent(
                            "Background",
                            value: model.backgroundConfiguration?.summary ?? "Original"
                        )
                        if let background = metadata.backgroundProcessing {
                            LabeledContent("Fitted model", value: background.modelTitle)
                            LabeledContent(
                                "Background samples",
                                value: "\(background.diagnostics.acceptedSamples) of \(background.diagnostics.candidateSamples)"
                            )
                        }
                        if let deconvolution = model.deconvolutionConfiguration {
                            LabeledContent("Deconvolution", value: "Light Richardson–Lucy")
                            LabeledContent(
                                "PSF FWHM",
                                value: deconvolution.psfFWHMPixels.formatted(
                                    .number.precision(.fractionLength(2))
                                ) + " px"
                            )
                            LabeledContent(
                                "Restoration",
                                value: "\(deconvolution.iterations) iterations · "
                                    + deconvolution.amount.formatted(
                                        .percent.precision(.fractionLength(0))
                                    )
                            )
                        } else {
                            LabeledContent("Deconvolution", value: "Off")
                        }
                    }
                    LabeledContent("Minimum", value: metadata.statistics.minimum.formatted())
                    LabeledContent("Maximum", value: metadata.statistics.maximum.formatted())
                    LabeledContent(
                        "Mean",
                        value: metadata.statistics.mean.formatted(
                            .number.precision(.fractionLength(2))
                        )
                    )
                    LabeledContent("Median", value: metadata.statistics.median.formatted())
                    LabeledContent(
                        "MAD",
                        value: metadata.statistics.mad.formatted(
                            .number.precision(.fractionLength(2))
                        )
                    )
                }

                if metadata.inputHistogram?.isValid == true
                    || metadata.displayHistogram?.isValid == true {
                    Section("Histograms") {
                        VStack(spacing: 12) {
                            if let histogram = metadata.inputHistogram, histogram.isValid {
                                LabeledHistogramView(
                                    title: "Input",
                                    axisTitle: "Pre-stretch level",
                                    histogram: histogram,
                                    isMonochrome: metadata.colorKind.hasPrefix("mono")
                                )
                            }
                            if let histogram = metadata.displayHistogram, histogram.isValid {
                                LabeledHistogramView(
                                    title: "Display",
                                    axisTitle: "Stretched level",
                                    histogram: histogram,
                                    isMonochrome: metadata.colorKind.hasPrefix("mono")
                                )
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            if let probe = model.frameProbe {
                Section("Frame") {
                    LabeledContent("Type", value: (probe.isMaster ? "Master " : "") + probe.role.capitalized)
                    if let filter = probe.signature.filter { LabeledContent("Filter", value: filter) }
                    if let exposure = probe.signature.exposureSeconds { LabeledContent("Exposure", value: "\(exposure.formatted()) s") }
                }
            }
            if model.frameProbe?.role != CalibrationFrameRole.flat {
                Section("Stars and sensor tilt") { starAnalysisDetails }
                Section("Plate solution") { solveDetails }
            }

            if let headers = model.metadata?.headers, !headers.isEmpty {
                Section("Image headers") {
                    HStack {
                        TextField("Search by keyword or value", text: $headerQuery)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Search image headers")
                        Button {
                            copyHeaders(visibleHeaders)
                        } label: {
                            Label("Copy Visible", systemImage: "doc.on.doc")
                        }
                        .disabled(visibleHeaders.isEmpty)
                    }

                    if visibleHeaders.isEmpty {
                        Text("No headers match this search.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(visibleHeaders) { entry in
                            LabeledContent(entry.key, value: entry.value)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.checkbox)
        .onChange(of: model.url) { _, _ in
            headerQuery = ""
        }
    }

    private var visibleHeaders: [ImageHeaderEntry] {
        guard let headers = model.metadata?.headers else { return [] }
        return ImageHeaderTools.entries(from: headers, matching: headerQuery)
    }

    private func copyHeaders(_ entries: [ImageHeaderEntry]) {
        guard !entries.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(ImageHeaderTools.copyText(for: entries), forType: .string)
    }

    @ViewBuilder
    private var starAnalysisDetails: some View {
        switch model.starAnalysisState {
        case .idle:
            if ImageCollection.isStackableImage(model.url) {
                Text("Measure stars, field tilt, and curvature in the linear "
                    + "source image. No plate solve or catalog is needed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button(action: onAnalyze) {
                    Label("Analyze Stars", systemImage: "star.circle")
                }
            } else {
                Text("Star measurement is available for FITS and XISF source images.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .analyzing:
            ProgressView("Measuring source stars…")
        case .failed(let message):
            Text(message)
                .font(.callout)
                .foregroundStyle(.red)
                .textSelection(.enabled)
            Button(action: onAnalyze) {
                Label("Try Again", systemImage: "star.circle")
            }
        case .analyzed(let analysis):
            let result = analysis.result
            Text(result.stars.isEmpty
                ? "No measurable stars were found."
                : "Measured \(result.stars.count) stars in the linear source image.")
                .font(.callout)
                .foregroundStyle(.secondary)
            LabeledContent("Stars", value: "\(result.stars.count)")
            if !result.stars.isEmpty {
                LabeledContent(
                    "Average HFR",
                    value: String(format: "%.2f px", result.averageHfr))
                LabeledContent(
                    "Average FWHM",
                    value: String(format: "%.2f px", result.averageFwhm))
            }
            LabeledContent(
                "Background", value: String(format: "%.2f", result.backgroundMean))
            LabeledContent(
                "Noise σ", value: String(format: "%.2f", result.noiseSigma))
            LabeledContent(
                "Corner tilt",
                value: result.tilt.tiltPercent.map {
                    String(format: "%.1f%%", $0)
                } ?? "Needs stars in all four corners")
            LabeledContent(
                "Field curvature",
                value: result.tilt.curvaturePercent.map {
                    String(format: "%+.1f%%", $0)
                } ?? "Needs four corners and center")
            if let confidence = Self.starAnalysisConfidence(analysis) {
                LabeledContent("Confidence", value: confidence)
            }
            if let corners = Self.spreadCorners(analysis) {
                LabeledContent("Sharpest corner", value: corners.sharpest)
                LabeledContent("Softest corner", value: corners.softest)
            }
            starTiltCellGrid(analysis)
            Text("Compare several frames: seeing, guiding, and wind can imitate "
                + "optical tilt.")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Button(action: onAnalyze) {
                Label("Analyze Again", systemImage: "star.circle")
            }
        }
    }

    @ViewBuilder
    private func starTiltCellGrid(_ analysis: StarAnalysisOverlayModel) -> some View {
        let sharpest = analysis.sharpestReliableHfr
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { col in
                        starTiltCellTile(
                            analysis.cellGrid[row * 3 + col],
                            row: row, col: col,
                            sharpestReliableHfr: sharpest)
                    }
                }
            }
        }
    }

    private func starTiltCellTile(
        _ cell: StarAnalysisCell?,
        row: Int,
        col: Int,
        sharpestReliableHfr: Double?
    ) -> some View {
        let kind = StarAnalysisOverlayGeometry.classifyCell(
            cell, sharpestReliableHfr: sharpestReliableHfr)
        return VStack(alignment: .leading, spacing: 2) {
            Text(Self.cellPositionName(row: row, col: col))
                .font(.caption.weight(.semibold))
            Text(cell?.medianHfr.map { String(format: "HFR %.2f px", $0) }
                ?? "No stars")
                .font(.caption.monospacedDigit())
            Text(Self.cellDetailText(cell))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 5).fill(Self.cellTileColor(kind)))
        .overlay(RoundedRectangle(cornerRadius: 5)
            .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1))
    }

    static func cellPositionName(row: Int, col: Int) -> String {
        switch (row, col) {
        case (0, 0): "Top left"
        case (0, 1): "Top"
        case (0, 2): "Top right"
        case (1, 0): "Left"
        case (1, 1): "Center"
        case (1, 2): "Right"
        case (2, 0): "Bottom left"
        case (2, 1): "Bottom"
        default: "Bottom right"
        }
    }

    static func cellDetailText(_ cell: StarAnalysisCell?) -> String {
        guard let cell else { return "No stars" }
        var text = "\(cell.starCount) star"
        if cell.starCount != 1 { text += "s" }
        if let eccentricity = cell.medianEccentricity {
            text += String(format: " · e %.2f", eccentricity)
        }
        if !StarAnalysisOverlayGeometry.isReliableCell(cell), cell.starCount > 0 {
            text += " · low sample"
        }
        return text
    }

    private static func cellTileColor(_ kind: StarAnalysisCellVisualKind) -> Color {
        switch kind {
        case .good: Color(red: 0.141, green: 0.690, blue: 0.357).opacity(0.212)
        case .warning: Color(red: 0.925, green: 0.663, blue: 0.176).opacity(0.243)
        case .poor: Color(red: 0.878, green: 0.282, blue: 0.282).opacity(0.243)
        case .neutral: Color(red: 0.5, green: 0.5, blue: 0.5).opacity(0.165)
        }
    }

    /// Confidence wording: a verdict computed from a sparse required region
    /// is flagged low, matching the geometry's reliability rules.
    static func starAnalysisConfidence(
        _ analysis: StarAnalysisOverlayModel
    ) -> String? {
        let result = analysis.result
        let corners = StarAnalysisCornerPosition.allCases.map { position in
            analysis.cellGrid[position.cell.row * 3 + position.cell.col]
        }
        let hasReliableCorners = corners.count == 4
            && corners.allSatisfy { StarAnalysisOverlayGeometry.isReliableCell($0) }
        let hasReliableCenter =
            StarAnalysisOverlayGeometry.isReliableCell(analysis.cellGrid[4])
        let lowConfidence =
            (result.tilt.tiltPercent != nil && !hasReliableCorners)
            || (result.tilt.curvaturePercent != nil
                && (!hasReliableCorners || !hasReliableCenter))
        if lowConfidence {
            return "Low — fewer than 3 stars in a required corner or center"
        }
        if result.tilt.tiltPercent != nil || result.tilt.curvaturePercent != nil {
            return "At least 3 stars in every required region"
        }
        return nil
    }

    /// Best/worst corner rows appear only when the corner spread means
    /// something.
    static func spreadCorners(
        _ analysis: StarAnalysisOverlayModel
    ) -> (sharpest: String, softest: String)? {
        let result = analysis.result
        let cornerCells = StarAnalysisCornerPosition.allCases.map { position in
            analysis.cellGrid[position.cell.row * 3 + position.cell.col]
        }
        guard cornerCells.allSatisfy({
            StarAnalysisOverlayGeometry.isReliableCell($0)
        }),
            StarAnalysisOverlayGeometry.hasMeaningfulReliableSpread(cornerCells),
            let best = result.tilt.bestCorner,
            let worst = result.tilt.worstCorner
        else { return nil }
        return (best.displayName, worst.displayName)
    }

    @ViewBuilder
    private var solveDetails: some View {
        switch model.solveState {
        case .idle:
            VStack(alignment: .leading, spacing: 10) {
                Text("Not solved")
                    .foregroundStyle(.secondary)
                Button(action: onSolve) {
                    Label("Solve Image", systemImage: "scope")
                }
                .disabled(model.image == nil)
            }
        case .solving:
            ProgressView("Solving…")
        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                Text(message)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                SettingsLink {
                    Label("Catalog Settings…", systemImage: "gearshape")
                }
            }
        case .solved(let solution):
            if let provenance = solution.provenanceDescription {
                if solution.solvedFrom == "header-unchecked" {
                    Label(provenance, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else {
                    Text(provenance).font(.callout)
                }
            }
            LabeledContent(
                "Elapsed",
                value: (Double(solution.elapsedMilliseconds) / 1_000).formatted(
                    .number.precision(.fractionLength(2))
                ) + " s"
            )
            LabeledContent("RA", value: solution.centerRaDegrees.formatted(.number.precision(.fractionLength(5))) + "°")
            LabeledContent("Dec", value: solution.centerDecDegrees.formatted(.number.precision(.fractionLength(5))) + "°")
            LabeledContent("Scale", value: solution.scaleArcsecPerPixel.formatted(.number.precision(.fractionLength(3))) + "″/px")
            LabeledContent("Matches", value: "\(solution.matchedStars)")
            LabeledContent("Detected", value: solution.detectedStars.formatted())
            LabeledContent("RMS", value: solution.rmsArcsec.formatted(.number.precision(.fractionLength(2))) + "″")
            if let captureTime = solution.captureTime {
                LabeledContent("Acquired", value: captureTime)
            }
            if let counts = solution.overlayCounts {
                LabeledContent("Deep sky", value: "\(counts["deep_sky"] ?? 0)")
                LabeledContent("Named stars", value: "\(counts["named_stars"] ?? 0)")
                LabeledContent("Transients", value: "\(counts["transients"] ?? 0)")
                LabeledContent("Solar system", value: "\(counts["minor_bodies"] ?? 0)")
            } else {
                LabeledContent("Sky objects", value: "\(solution.objectPositions.count)")
            }
            LabeledContent(
                "Detected diagnostics",
                value: solution.detectedStarPositions.count.formatted()
            )
            LabeledContent(
                "Catalog diagnostics",
                value: solution.catalogStarPositions.count.formatted()
            )
            if let error = solution.objectCatalogError {
                Text("Object overlay unavailable: \(error)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let reasons = solution.overlayUnavailableReasons {
                ForEach(reasons.keys.sorted(), id: \.self) { key in
                    if key != "deep_sky", key != "named_stars", let reason = reasons[key] {
                        Text("\(overlayLayerName(key)): \(reason)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            Button {
                onExportWCS(solution)
            } label: {
                Label("Export WCS…", systemImage: "square.and.arrow.up")
            }
        }
    }

    private func overlayLayerName(_ key: String) -> String {
        switch key {
        case "transients": "Transients"
        case "historical_transients": "Older transients"
        case "minor_bodies": "Solar system"
        case "field_stars": "Field stars"
        default: key
        }
    }
}

private struct FlatInspectionDetails: View {
    @ObservedObject var model: ImageDocumentModel
    private var options: FlatQualityOptions { model.flatInspectionOptions }

    private var isInspecting: Bool {
        if case .inspecting = model.flatInspectionState { return true }
        return false
    }

    var body: some View {
        Group {
            Text("Measure the linear source flat before viewer adjustments. Set the saturation level to match the file's sample units.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Measurement settings") {
                TextField("Saturation level", value: $model.flatInspectionOptions.fullScale, format: .number)
                    .help("Usually 65535 for 16-bit ADU, or 1 for normalized samples.")
                Toggle("Estimate dust distance", isOn: $model.flatInspectionOptions.useOptics)
                if options.useOptics {
                    TextField("Focal ratio (f/)", value: $model.flatInspectionOptions.focalRatio, format: .number)
                    TextField("Binned pixel size (µm)", value: $model.flatInspectionOptions.pixelSizeUm, format: .number)
                    TextField("Obstruction (%)", value: Binding(get: { options.obstruction * 100 }, set: { model.flatInspectionOptions.obstruction = $0 / 100 }), format: .number)
                }
                if let message = options.validationMessage { Text(message).font(.caption).foregroundStyle(.red) }
            }
            .disabled(isInspecting)
            Button("Inspect Flat") { model.inspectFlat(options: options) }
                .disabled(isInspecting || options.validationMessage != nil)
            switch model.flatInspectionState {
            case .idle: EmptyView()
            case .inspecting: ProgressView("Measuring flat…")
            case .failed(let message): Text(message).foregroundStyle(.red).textSelection(.enabled)
            case .inspected(let result):
                if result.options != options {
                    Text("Settings changed. Inspect again to update the measurements.").font(.caption).foregroundStyle(.orange)
                } else {
                    measurements(result)
                }
            }
        }
    }

    private func measurements(_ result: FlatInspection) -> some View {
        let measured = result.measurement
        return Group {
            if let verdict = result.verdict {
                measurementRow("Single-frame grade", value: verdict.grade.capitalized)
                ForEach(Array(verdict.findings.enumerated()), id: \.offset) { _, finding in
                    Text(finding.description).font(.caption).textSelection(.enabled)
                }
                Text("Uses Seiza's default single-frame screening. Group stability and matching are reviewed in Stack Images.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Processed or master flat: exposure grading is unavailable. Levels and clipping describe these stored samples.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            measurementRow("Median level", value: measured.level.formatted(.number.precision(.fractionLength(2))))
            measurementRow("Saturation level", value: measured.fullScale.formatted())
            ForEach(Array(measured.channelLevels.enumerated()), id: \.offset) { index, level in
                measurementRow("Channel \(index + 1) median", value: level.formatted(.number.precision(.fractionLength(2))))
            }
            measurementRow("Clipped samples", value: percent(measured.clippedFraction))
            measurementRow("Response noise", value: percent(measured.noise))
            measurementRow("Detection depth", value: percent(measured.detectionDepth))
            measurementRow("Dust features", value: measured.featureCount.formatted())
            measurementRow("Vignetting regions", value: measured.vignetting.count.formatted())
            illumination(measured.illumination)
            DisclosureGroup("Dust locations and geometry") {
                Text("Steady dust is what flats correct. A single flat cannot show whether dust changed between sessions.")
                    .font(.caption).foregroundStyle(.secondary)
                // Keep a large native detection list from expanding the inspector indefinitely.
                ForEach(Array(measured.features.prefix(50).enumerated()), id: \.offset) { _, feature in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(feature.shape.capitalized) · depth \(percent(feature.depth))")
                        Text(String(format: "(%.1f, %.1f) px · radius %.1f px", feature.x, feature.y, feature.radius))
                        if let distance = feature.distanceMm { Text(String(format: "About %.2f mm from the sensor", distance)) }
                    }.font(.caption).textSelection(.enabled)
                }
                if measured.features.count > 50 { Text("Showing the first 50 of \(measured.features.count) recorded features.").font(.caption).foregroundStyle(.secondary) }
            }
            if !measured.vignetting.isEmpty {
                DisclosureGroup("Vignetting details") {
                    ForEach(Array(measured.vignetting.enumerated()), id: \.offset) { _, region in
                        Text("\(region.edge.capitalized) · area \(percent(region.area)) · depth \(percent(region.depth))")
                            .font(.caption).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func measurementRow(_ title: String, value: String) -> some View {
        LabeledContent(title, value: value)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .accessibilityAddTraits(.isStaticText)
    }

    private func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(2))) }

    private func illumination(_ map: FlatQualityMeasurement.Illumination) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Illumination response").font(.caption.weight(.semibold))
            if map.columns > 0, map.rows > 0, map.response.count == map.columns * map.rows {
                let low = map.response.min() ?? 0, high = map.response.max() ?? 1
                Canvas { context, size in
                    let width = size.width / Double(map.columns), height = size.height / Double(map.rows)
                    for (index, response) in map.response.enumerated() {
                        let level = high > low ? min(1, max(0, (response - low) / (high - low))) : 0.5
                        let rect = CGRect(x: Double(index % map.columns) * width, y: Double(index / map.columns) * height, width: width, height: height)
                        context.fill(Path(rect), with: .color(Color(white: level)))
                    }
                }
                .aspectRatio(Double(map.columns) / Double(map.rows), contentMode: .fit)
                .frame(maxHeight: 180)
                .accessibilityLabel("Coarse flat illumination response, scaled from \(low) to \(high)")
                Text(String(format: "Relative response %.3f–%.3f · top-left image origin", low, high))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
