import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Uses the same versioned interchange format as the Windows Processing panel.
struct ProcessingRecipe: Codable {
    let schema: String
    let version: Int
    let processing: FITSImageProcessingConfiguration

    init(_ processing: FITSImageProcessingConfiguration) {
        schema = "org.seiza.image-processing"
        version = 1
        self.processing = processing
    }

    static func decode(_ data: Data) throws -> FITSImageProcessingConfiguration {
        guard data.count <= 1_048_576 else { throw SeizaCoreError.message("The processing recipe is too large.") }
        let decoder = JSONDecoder()
        let result: FITSImageProcessingConfiguration
        if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], root["schema"] != nil {
            let recipe = try decoder.decode(Self.self, from: data)
            guard recipe.schema == "org.seiza.image-processing", recipe.version == 1 else {
                throw SeizaCoreError.message("This processing recipe version is unsupported.")
            }
            result = recipe.processing
        } else {
            result = try decoder.decode(FITSImageProcessingConfiguration.self, from: data)
        }
        return .init(stretchStack: result.stretchStack, backgroundConfiguration: result.backgroundConfiguration,
                     deconvolution: result.deconvolution, ai: result.ai)
    }

    static func url(for source: URL) -> URL { source.appendingPathExtension("seiza.json") }

    // A single Finder document grant can exclude its siblings. Remember a folder only
    // when the user selects it to save a recipe. Opening images never prompts.
    private static func folderKey(_ source: URL) -> String {
        "processingFolder:" + source.deletingLastPathComponent().standardizedFileURL.path
    }
    private static func rememberedFolder(for source: URL) -> URL? {
        guard let data = UserDefaults.standard.data(forKey: folderKey(source)) else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                        relativeTo: nil, bookmarkDataIsStale: &stale)
    }
    @MainActor static func grantSaveAccess(for source: URL) throws {
        let folder = source.deletingLastPathComponent()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder
        panel.prompt = "Allow Access"
        panel.message = "Choose the image’s folder to save its processing settings."
        guard panel.runModal() == .OK, let selected = panel.url else { throw CancellationError() }
        guard selected.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path else {
            throw SeizaCoreError.message("Choose the folder containing " + source.lastPathComponent + ".")
        }
        let data = try selected.bookmarkData(options: .withSecurityScope,
                                             includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: folderKey(source))
    }

    private final class Presenter: NSObject, NSFilePresenter {
        let primaryPresentedItemURL: URL?
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        init(_ source: URL) {
            primaryPresentedItemURL = source
            presentedItemURL = ProcessingRecipe.url(for: source)
        }
    }
    private static func coordinate<T>(_ source: URL, write: Bool, access: (URL) throws -> T) throws -> T {
        let folder = rememberedFolder(for: source)
        let accessFolder = folder?.startAccessingSecurityScopedResource() == true
        defer { if accessFolder { folder?.stopAccessingSecurityScopedResource() } }
        let presenter = Presenter(source)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var error: NSError?
        var result: Result<T, Error>?
        let destination = url(for: source)
        let accessor: (URL) -> Void = { url in result = Result { try access(url) } }
        if write {
            coordinator.coordinate(writingItemAt: destination, options: .forReplacing, error: &error, byAccessor: accessor)
        } else {
            coordinator.coordinate(readingItemAt: destination, options: [], error: &error, byAccessor: accessor)
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    static func read(for source: URL) throws -> FITSImageProcessingConfiguration? {
        // Most images have no recipe. Probing never creates a file or opens a save panel.
        do {
            return try coordinate(source, write: false) { url in
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                return try decode(file.read(upToCount: 1_048_577) ?? Data())
            }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) {
            return nil
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            error.code == NSFileReadNoPermissionError && !FileManager.default.fileExists(atPath: url(for: source).path) {
            // A single-file grant can hide a nonexistent sibling, too.
            return nil
        }
    }

    func save(beside source: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try Self.coordinate(source, write: true) { try data.write(to: $0, options: .atomic) }
    }
}

/// AppKit owns the mouse sequence so the processing scroll view cannot take a rectangle drag.
struct AIRegionPicker: NSViewRepresentable {
    let width: Int
    let height: Int
    let selected: (AIRegion) -> Void

    func makeNSView(context: Context) -> Canvas { Canvas() }
    func updateNSView(_ view: Canvas, context: Context) {
        view.selected = { rect in
            let x = min(width - 1, max(0, Int(floor(rect.minX * CGFloat(width)))))
            let y = min(height - 1, max(0, Int(floor(rect.minY * CGFloat(height)))))
            let right = min(width, max(x + 1, Int(ceil(rect.maxX * CGFloat(width)))))
            let bottom = min(height, max(y + 1, Int(ceil(rect.maxY * CGFloat(height)))))
            selected(AIRegion(x: x, y: y, width: right - x, height: bottom - y))
        }
    }

    final class Canvas: NSView {
        override var isFlipped: Bool { true }
        var selected: ((CGRect) -> Void)?
        private var start: CGPoint?
        private var selection: CGRect? { didSet { needsDisplay = true } }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func mouseDown(with event: NSEvent) {
            start = convert(event.locationInWindow, from: nil)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let end = convert(event.locationInWindow, from: nil)
            selection = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                               width: abs(start.x - end.x), height: abs(start.y - end.y)).intersection(bounds)
        }
        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            defer { start = nil; selection = nil }
            guard let r = selection, !r.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
            selected?(CGRect(x: r.minX / bounds.width, y: r.minY / bounds.height,
                             width: r.width / bounds.width, height: r.height / bounds.height))
        }
        override func draw(_ dirtyRect: NSRect) {
            guard let selection else { return }
            NSColor.systemYellow.setStroke()
            NSBezierPath(rect: selection).stroke()
        }
    }
}

struct AIProcessingControls: View {
    @ObservedObject var model: ImageDocumentModel
    @Binding var stack: AIProcessingStack?
    private var settings: AIProcessing? {
        get { stack?.noise }
        nonmutating set {
            var draft = stack ?? AIProcessingStack()
            draft.noise = newValue
            stack = draft.enabled
        }
    }
    @Binding var region: AIRegion?
    @Binding var fullPreview: Bool
    @Binding var showOutline: Bool
    @State private var retained = AIProcessing()
    @State private var expanded = true
    @State private var advanced = false
    @State private var models: [String] = []
    @State private var devices = ["cpu"]
    @State private var confirmRemove = false
    @State private var published: [String] = []
    @State private var busy = false
    @State private var message: String?

    private var parameters: Binding<AIProcessing> {
        Binding(get: { settings ?? retained }, set: { settings = $0; retained = $0 })
    }
    private var selection: Binding<Bool> {
        Binding(get: { settings != nil }, set: { on in
            if let settings { retained = settings }
            settings = on ? retained : nil
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AIFileStageControls(tool: .sharpen, stack: $stack)
            AIFileStageControls(tool: .starless, stack: $stack)
            Toggle("AI Noise Reduction", isOn: selection)
                .disabled(!AIRestoration.supported)
            if !AIRestoration.supported {
                Text("Requires Apple silicon.").font(.caption).foregroundStyle(.secondary)
            } else if settings != nil {
                DisclosureGroup("Noise reduction settings", isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 9) {
                        band("Grain", parameters.high)
                        band("Mottle", parameters.low)
                        HStack {
                            Text("Noise scale")
                            TextField("Pixels", value: parameters.scale, format: .number)
                                .frame(width: 60)
                            Text("px").foregroundStyle(.secondary)
                        }
                        DisclosureGroup("Model and device", isExpanded: $advanced) {
                            modelControls.padding(.top, 6)
                        }
                        if busy { ProgressView().controlSize(.small) }
                        if let message { Text(message).font(.caption).textSelection(.enabled) }
                    }.padding(.top, 8)
                }
            }
            if let stack, AIRestoration.supported {
                if stack.supportsRegion {
                    Picker("Preview", selection: $fullPreview) {
                        Text("Selected Rectangle").tag(false)
                        Text("Full Image").tag(true)
                    }
                    if !fullPreview, let image = model.image, let metadata = model.metadata {
                        rectanglePicker(image, width: metadata.width, height: metadata.height)
                        Toggle("Show rectangle outline", isOn: $showOutline)
                    }
                }
                if !fullPreview, let split = stack.starRemoval {
                    if stack.sharpen != nil {
                        Text("Sharpen runs on the full image before star removal.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !stack.layer.independentOfGalaxySplit, (split.galaxies ?? 1) < 1 {
                        Text("Separating galaxies requires measuring the sky across the full image.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if model.isPreviewRendering {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(model.previewProgress ?? "Updating preview…")
                    }.font(.caption)
                } else if let error = model.previewError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                } else {
                    ForEach(model.aiNotes, id: \.self) { note in
                        Text(note)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                AIExportControls(source: model.url, stack: stack)
            }
        }.onChange(of: advanced) { _, open in
            if open {
                manage { try AIRestoration.shared.installed().map(\.name) }
                Task {
                    do { devices = try await Task.detached { try AIRestoration.shared.backends() }.value }
                    catch { message = error.localizedDescription }
                }
            }
        }
    }

    private func band(_ title: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title).frame(width: 48, alignment: .leading)
            Slider(value: value, in: 0...1).accessibilityLabel(title)
            Text(value.wrappedValue, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                .frame(width: 42, alignment: .trailing)
        }
    }

    private func rectanglePicker(_ image: CGImage, width: Int, height: Int) -> some View {
        Image(decorative: image, scale: 1).resizable().aspectRatio(CGFloat(width) / CGFloat(max(1, height)), contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    let sx = geo.size.width / CGFloat(width), sy = geo.size.height / CGFloat(height)
                    let r = region ?? AIRegion.center(width: width, height: height)
                    if showOutline {
                        Rectangle().stroke(.yellow, lineWidth: 1.5)
                            .frame(width: CGFloat(r.width) * sx, height: CGFloat(r.height) * sy)
                            .position(x: (CGFloat(r.x) + CGFloat(r.width) / 2) * sx, y: (CGFloat(r.y) + CGFloat(r.height) / 2) * sy)
                    }
                    AIRegionPicker(width: width, height: height) { region = $0 }
                }
            }.frame(maxHeight: 160).help("Drag across the image to select a preview rectangle.")
            .accessibilityLabel("Preview rectangle")
    }
    private var modelControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Model", selection: parameters.model) {
                Text("Recommended").tag(nil as String?)
                ForEach(Set(models + published + [settings?.model].compactMap { $0 }).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
            }
            HStack {
                Button("Check for Models") {
                    busy = true
                    Task {
                        do {
                            published = try await Task.detached {
                                try AIRestoration.shared.catalog().models.map(\.name)
                                    .filter { !$0.hasPrefix("sharpen-") && !$0.hasPrefix("starless-") }
                            }.value
                        }
                        catch { message = error.localizedDescription }
                        busy = false
                    }
                }
                Button("Download or Update") {
                    let name = settings?.model
                    manage { _ = try AIRestoration.shared.update(name); return try AIRestoration.shared.installed().map(\.name) }
                }
                Button("Import…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    manage {
                        let grant = url.startAccessingSecurityScopedResource()
                        defer { if grant { url.stopAccessingSecurityScopedResource() } }
                        _ = try AIRestoration.shared.importBundle(url)
                        return try AIRestoration.shared.installed().map(\.name)
                    }
                }
            }.controlSize(.small)
            Picker("Device", selection: parameters.backend) {
                Text("Automatic").tag(nil as String?)
                ForEach(devices, id: \.self) {
                    Text(["cpu": "CPU", "neural-engine": "Neural Engine", "coreml-gpu": "Core ML GPU",
                          "coreml-gpu+neural-engine": "GPU + Neural Engine",
                          "coreml-cpu": "Core ML CPU", "webgpu": "WebGPU"][$0] ?? $0).tag(Optional($0))
                }
            }
            Picker("Precision", selection: parameters.precision) {
                Text("Automatic").tag(nil as String?)
                Text("Float 32").tag(Optional("f32"))
                Text("Float 16").tag(Optional("f16"))
            }
            TextField("Tile size (automatic)", value: parameters.tile, format: .number)
            if let selected = settings?.model, models.contains(selected) {
                HStack {
                    Button("Verify Model") {
                        manage { try AIRestoration.shared.verify(selected); return try AIRestoration.shared.installed().map(\.name) }
                    }
                    Button("Remove…") { confirmRemove = true }
                }
                .confirmationDialog("Remove " + selected + "?", isPresented: $confirmRemove) {
                    Button("Remove Model", role: .destructive) {
                        // Disabling the step prevents a new preview from downloading the model again.
                        settings = nil
                        retained.model = nil
                        manage { try AIRestoration.shared.remove(selected); return try AIRestoration.shared.installed().map(\.name) }
                    }
                }
            }
        }.disabled(busy)
    }
    private func manage(_ work: @escaping () throws -> [String]) {
        busy = true
        message = nil
        Task {
            do { models = try await Task.detached { try work() }.value }
            catch { message = error.localizedDescription }
            busy = false
        }
    }

}

/// Holds the selected linear image and its siblings for the duration of a save.
struct AIFileExport {
    let image: AIPreparedImage
    let original: URL

    private var stem: String { original.deletingPathExtension().lastPathComponent }

    func save(to destination: URL, cancel: AICancellation) throws {
        func protectSource() throws {
            guard !StackInputProtection.sameFile(destination, original),
                  !StackInputProtection.sameFile(destination, image.url)
            else { throw SeizaCoreError.message("Choose a separate destination to preserve the source image.") }
        }
        try protectSource()
        let fm = FileManager.default
        let directory = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                   appropriateFor: destination, create: true)
        defer { try? fm.removeItem(at: directory) }
        let staging = directory.appendingPathComponent("processed.fits")
        try fm.copyItem(at: image.url, to: staging)
        try cancel.check()
        try protectSource()
        if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: staging) }
        else { try fm.moveItem(at: staging, to: destination) }
    }

    func saveLayers(in parent: URL, cancel: AICancellation) throws -> URL {
        guard let result = image.result, result.layers.contains(.starless) else {
            throw SeizaCoreError.message("Enable Star Removal to save a layer set.")
        }
        let access = parent.startAccessingSecurityScopedResource()
        defer { if access { parent.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let staging = parent.appendingPathComponent(".seiza-layers-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        for item in result.layers {
            try cancel.check()
            try fm.copyItem(at: result.url(for: item), to: staging.appendingPathComponent(item.filename))
        }
        let name = stem + "-star-removal"
        var destination = parent.appendingPathComponent(name, isDirectory: true)
        var number = 2
        while fm.fileExists(atPath: destination.path) {
            destination = parent.appendingPathComponent("\(name) \(number)", isDirectory: true)
            number += 1
        }
        try cancel.check()
        try fm.moveItem(at: staging, to: destination)
        return destination
    }
}

@MainActor
final class AIFileOperation: ObservableObject {
    @Published var signal: AICancellation?
    @Published var status: String?
    var busy: Bool { signal != nil }

    func reset() {
        signal?.cancel()
        signal = nil
        status = nil
    }

    func perform(_ message: String, work: @escaping (AICancellation) async throws -> Void) {
        guard !busy else { return }
        status = message
        let id = UUID()
        generation = id
        let cancel = AICancellation { [weak self] text in
            DispatchQueue.main.async {
                if self?.generation == id, self?.busy == true { self?.status = text }
            }
        }
        signal = cancel
        Task {
            defer { if signal === cancel { signal = nil } }
            do {
                try await work(cancel)
                if signal === cancel { status = nil }
            } catch {
                guard signal === cancel else { return }
                status = error is CancellationError ? "Canceled." : error.localizedDescription
            }
        }
    }

    private var generation = UUID()
}

private struct AIExportControls: View {
    let source: URL
    let stack: AIProcessingStack
    @StateObject private var operation = AIFileOperation()
    @State private var saved: URL?
    @State private var layerFolder: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Save Linear AI FITS…") { save(set: false) }
                if stack.starRemoval != nil {
                    Button("Save FITS Layer Set…") { save(set: true) }
                }
            }
            .disabled(operation.busy || (try? stack.validate()) == nil)
            if operation.busy {
                Button("Cancel Export") { operation.signal?.cancel() }
            }
            if let status = operation.status { Text(status).font(.caption) }
            if let saved {
                HStack {
                    Text("Saved " + saved.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    if let layerFolder {
                        Button("Open Layers") {
                            for layer in AIFileToolSettings(tool: .starless).layers {
                                NSWorkspace.shared.open([layerFolder.appendingPathComponent(layer.filename)],
                                                        withApplicationAt: Bundle.main.bundleURL,
                                                        configuration: .init()) { _, error in
                                    if let error { DispatchQueue.main.async { operation.status = error.localizedDescription } }
                                }
                            }
                        }
                    }
                }.font(.caption)
            }
        }
        .onChange(of: source) { _, _ in operation.reset(); saved = nil }
    }

    private func save(set: Bool) {
        let panel: NSSavePanel
        if set {
            let folder = NSOpenPanel()
            folder.canChooseDirectories = true
            folder.canChooseFiles = false
            folder.prompt = "Save Layers Here"
            folder.message = "Save the four aligned linear layers before noise reduction."
            panel = folder
        } else {
            panel = NSSavePanel()
            panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-" + stack.outputName
            panel.allowedContentTypes = [UTType(filenameExtension: "fits") ?? .data]
        }
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        var settings = stack
        if set { settings.noise = nil }
        let request = settings
        saved = nil
        operation.perform("Saving linear FITS…") { cancel in
            let target = try await Task.detached(priority: .userInitiated) {
                let image = try AIRestoration.shared.prepareStack(source, settings: request, cancel: cancel)
                let export = AIFileExport(image: image, original: source)
                if set { return try export.saveLayers(in: destination, cancel: cancel) }
                try export.save(to: destination, cancel: cancel)
                return destination
            }.value
            saved = target
            layerFolder = set ? target : nil
        }
    }
}

private struct AIFileStageControls: View {
    let tool: AIFileTool
    @Binding var stack: AIProcessingStack?
    @State private var expanded = true
    @State private var retained: AIFileToolSettings?
    @State private var widths = (stars: 0.46, detail: 0.35)

    private var current: AIFileToolSettings? {
        tool == .sharpen ? stack?.sharpen : stack?.starRemoval
    }

    private func update(_ settings: AIFileToolSettings?) {
        var draft = stack ?? AIProcessingStack()
        if tool == .sharpen {
            draft.sharpen = settings
        } else {
            draft.starRemoval = settings
            if settings == nil { draft.layer = .starless }
        }
        stack = draft.enabled
    }

    private var parameters: Binding<AIFileToolSettings> {
        Binding(get: {
            current ?? retained ?? AIFileToolSettings(tool: tool, galaxies: tool == .starless ? 0 : nil)
        }, set: update)
    }

    private var enabled: Binding<Bool> {
        Binding(get: { current != nil }, set: { on in
            if let current { retained = current }
            update(on ? parameters.wrappedValue : nil)
        })
    }

    private var defaults: Binding<Bool> {
        Binding(get: { current?.stars == nil && current?.detail == nil }, set: { on in
            var next = parameters.wrappedValue
            if on { widths = (next.stars ?? 0.46, next.detail ?? 0.35) }
            next.stars = on ? nil : widths.stars
            next.detail = on ? nil : widths.detail
            update(next)
        })
    }

    var body: some View {
        Toggle("AI " + tool.title, isOn: enabled).disabled(!AIRestoration.supported)
        if let current, AIRestoration.supported {
            DisclosureGroup(tool == .sharpen ? "Sharpen settings" : "Star removal settings", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 9) {
                    if tool == .starless {
                        Picker("Layer", selection: Binding(get: { stack?.layer ?? .starless }, set: { stack?.layer = $0 })) {
                            ForEach(current.layers, id: \.self) { Text($0.title).tag($0) }
                        }
                        amount("Keep halos", parameters.halos, fallback: 0)
                        // Older recipes omit this value and use the x74 model default.
                        amount("Keep galaxies", parameters.galaxies, fallback: 1)
                        if stack?.layer == .galaxies, (current.galaxies ?? 1) == 1 {
                            Text("Lower Keep galaxies to see the Galaxies layer.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Toggle("Use model defaults", isOn: defaults)
                        if !defaults.wrappedValue {
                            amount("Star width", parameters.stars, fallback: 0.46)
                            amount("Detail width", parameters.detail, fallback: 0.35)
                        }
                    }
                    DisclosureGroup("Model and device") {
                        LabeledContent("Model", value: tool.modelName)
                        Picker("Device", selection: parameters.backend) {
                            Text("Automatic").tag(nil as String?)
                            Text("CPU").tag(Optional("cpu"))
                        }
                    }
                }.padding(.top, 8)
            }
        }
    }

    private func amount(_ title: String, _ setting: Binding<Double?>, fallback: Double) -> some View {
        let value = Binding(get: { setting.wrappedValue ?? fallback }, set: { setting.wrappedValue = $0 })
        let range = tool == .sharpen ? 0.01...1 : 0...1
        return HStack {
            Text(title).frame(width: 92, alignment: .leading)
            Slider(value: value, in: range, step: 0.01).accessibilityLabel(title)
            Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit().frame(width: 42, alignment: .trailing)
        }
    }
}
