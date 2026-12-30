import CryptoKit
import Foundation

struct AIProcessing: Codable, Equatable {
    var model: String?
    var backend: String?
    var precision: String?
    var tile: Int?
    var deviceId: Int?
    var high = 1.0
    var low = 1.0
    var scale = 5.0

    func validate() throws {
        guard (0...1).contains(high), (0...1).contains(low), scale > 0, scale <= 100,
              tile.map({ $0 > 0 }) ?? true, deviceId.map({ $0 >= 0 }) ?? true,
              model.map({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\\") }) ?? true
        else { throw SeizaCoreError.message("Invalid noise model or reduction settings.") }
    }
}

/// Stages run in this order so star measurements see the original field.
/// The selected output is independent of the inference/cache key.
struct AIProcessingStack: Equatable {
    var noise: AIProcessing?
    var sharpen: AIFileToolSettings?
    var starRemoval: AIFileToolSettings?
    var layer: AIFileLayer = .starless

    var supportsRegion: Bool { enabled != nil }

    func fileStages(region: AIRegion?) -> [(settings: AIFileToolSettings, region: AIRegion?)] {
        var stages: [(AIFileToolSettings, AIRegion?)] = []
        if let sharpen {
            // The star fit must see consistent inputs across the entire field.
            stages.append((sharpen, starRemoval == nil ? region : nil))
        }
        if var split = starRemoval {
            // Stars and spikes are independent of galaxy retention. Only a
            // transient preview of those layers can skip galaxy separation.
            if region != nil && layer.independentOfGalaxySplit {
                split.galaxies = 1
            }
            stages.append((split, region))
        }
        return stages
    }

    var enabled: Self? { noise == nil && sharpen == nil && starRemoval == nil ? nil : self }
    var output: AIFileLayer {
        if noise != nil { return .denoised }
        return starRemoval == nil ? .sharpened : layer
    }

    var availableOutputs: [AIFileLayer] {
        var outputs = sharpen?.layers ?? []
        outputs += starRemoval?.layers ?? []
        if noise != nil { outputs.append(.denoised) }
        return outputs
    }

    /// Pick the shortest pipeline that produces all requested full-size files.
    /// Denoising uses the layer being viewed, even if it isn't exported separately.
    func exporting(_ outputs: Set<AIFileLayer>) throws -> Self {
        guard !outputs.isEmpty, outputs.isSubset(of: availableOutputs) else {
            throw SeizaCoreError.message("Choose an available FITS output.")
        }
        var request = self
        if !outputs.contains(.denoised) {
            request.noise = nil
            if let selected = starRemoval?.layers.first(where: outputs.contains) {
                request.layer = selected
            } else {
                request.starRemoval = nil
                request.layer = .starless
            }
        }
        try request.validate()
        return request
    }

    func validate() throws {
        try noise?.validate()
        guard sharpen.map({ $0.tool == .sharpen }) ?? true,
              starRemoval.map({ $0.tool == .starless && $0.layers.contains(layer) }) ?? (layer == .starless)
        else { throw SeizaCoreError.message("Invalid AI processing stage or layer.") }
        try sharpen?.validate()
        try starRemoval?.validate()
    }
}

/// Retain the working files while rendering or exporting, even after cache eviction.
struct AIPreparedImage {
    let url: URL
    let results: [AIFileTool: AIFileResult]
    let denoised: AILinearFile?
    let notes: [String]

    func url(for output: AIFileLayer) throws -> URL {
        if output == .denoised, let denoised { return denoised.url }
        guard let result = results.values.first(where: { $0.layers.contains(output) }) else {
            throw SeizaCoreError.message("The \(output.title) output is unavailable.")
        }
        return result.url(for: output)
    }
}

struct AIRegion: Equatable {
    let x, y, width, height: Int

    static func center(width: Int, height: Int) -> Self {
        let w = min(width, 768), h = min(height, 768)
        return Self(x: (width - w) / 2, y: (height - h) / 2, width: w, height: h)
    }
}

final class AICancellation: @unchecked Sendable {
    let signal = seiza_cancel_signal_create()
    private let lock = NSLock()
    private var cancelled = false
    private let progress: ((String) -> Void)?
    private var nextUpdate = Date.distantPast
    init(progress: ((String) -> Void)? = nil) { self.progress = progress }
    func report(_ message: String) {
        let now = Date()
        guard lock.withLock({
            guard !cancelled, now >= nextUpdate else { return false }
            nextUpdate = now.addingTimeInterval(0.2)
            return true
        }) else { return }
        progress?(message)
    }
    func cancel() {
        lock.withLock { cancelled = true }
        seiza_cancel_signal_cancel(signal)
    }
    func check() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }
    deinit { seiza_cancel_signal_free(signal) }
}

/// Each renderer retains its own file lease. Eviction never removes a file still being read.
final class AILinearFile: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".fits")
    deinit { try? FileManager.default.removeItem(at: url) }
}

enum AIFileTool: String, CaseIterable, Codable, Sendable {
    case sharpen, starless

    var title: String { self == .sharpen ? "Sharpen" : "Star Removal" }
    var modelName: String { self == .sharpen ? "sharpen-v1-s102" : "starless-v1-x74" }
}

enum AIFileLayer: String, Codable, Sendable {
    case starless, stars, spikes, galaxies, sharpened, denoised

    var independentOfGalaxySplit: Bool { self == .stars || self == .spikes }
    var title: String { self == .spikes ? "Diffraction Spikes" : rawValue.capitalized }
    var filename: String { (self == .spikes ? "diffraction-spikes" : rawValue) + ".fits" }
}

final class AIFileResult: Sendable {
    let folder: URL
    let layers: [AIFileLayer]

    init(layers: [AIFileLayer]) throws {
        self.layers = layers
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("seiza-model-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    func url(for layer: AIFileLayer) -> URL { folder.appendingPathComponent(layer.filename) }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

struct AIFileToolSettings: Equatable, Codable, Sendable {
    let tool: AIFileTool
    var backend: String? = nil
    var halos: Double? = nil
    var galaxies: Double? = nil
    var stars: Double? = nil
    var detail: Double? = nil

    var layers: [AIFileLayer] {
        guard tool == .starless else { return [.sharpened] }
        return [.starless, .stars, .spikes, .galaxies]
    }

    func validate() throws {
        guard backend == nil || backend == "cpu",
              [halos, galaxies].allSatisfy({ $0.map { (0...1).contains($0) } ?? true }),
              [stars, detail].allSatisfy({ $0.map { $0 > 0 && $0 <= 1 } ?? true })
        else { throw SeizaCoreError.message("Invalid AI device, retention, or sharpening width.") }
    }

    func request(output: AIFileResult, region: AIRegion? = nil, starData: String? = nil, objects: String? = nil) throws -> String {
        try validate()
        var fields: [String: Any]
        switch tool {
        case .starless:
            var kept: [String: Double] = [:]
            kept["halos"] = halos
            kept["galaxies"] = galaxies
            let paths = Dictionary(uniqueKeysWithValues: output.layers.map { ($0.rawValue, output.url(for: $0).path) })
            var sources: [String: String] = [:]
            sources["starData"] = starData
            sources["objects"] = objects
            fields = ["outputs": paths, "kept": kept, "sources": sources]
        case .sharpen:
            var widths: [String: Double] = [:]
            widths["stars"] = stars
            widths["rest"] = detail
            fields = widths
        }
        if let region {
            fields["region"] = ["x": region.x, "y": region.y, "width": region.width, "height": region.height]
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
    }
}

/// AIRestoration serializes access. Cache entries and open documents have
/// independent lifetimes, even when several windows share the same result.
struct AIFileResultCache {
    let root: URL
    var budget: UInt64 = 4 << 30
    var capacity = 12
    private let fm = FileManager.default

    private struct Manifest: Codable {
        var digests: [String: String] = [:]
        let notes: [String]
    }

    static func digest(_ url: URL, cancel: AICancellation) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 1 << 20), !bytes.isEmpty {
            try cancel.check()
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func key(sourceDigest: String, fileExtension: String, settings: AIFileToolSettings,
                    card: String, version: String, backend: String, tile: Int, dependencies: Data) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let fields = ["v1", sourceDigest, fileExtension.lowercased(), settings.tool.modelName,
                      try encoder.encode(settings).base64EncodedString(), card, version, backend, String(tile),
                      dependencies.base64EncodedString()]
        return SHA256.hash(data: try encoder.encode(fields)).map { String(format: "%02x", $0) }.joined()
    }

    func read(_ key: String, layers: [AIFileLayer], cancel: AICancellation) throws -> (AIFileResult, [String])? {
        let entry = root.appendingPathComponent(key)
        do {
            let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: entry.appendingPathComponent("manifest.json")))
            let output = try AIFileResult(layers: layers)
            for layer in layers {
                try cancel.check()
                let copy = output.url(for: layer)
                try fm.copyItem(at: entry.appendingPathComponent(layer.filename), to: copy)
                guard try Self.digest(copy, cancel: cancel) == manifest.digests[layer.filename] else { return nil }
            }
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: entry.path)
            return (output, manifest.notes)
        } catch {
            try cancel.check()
            return nil
        }
    }

    func store(_ key: String, output: AIFileResult, notes: [String], cancel: AICancellation) throws {
        let staging = root.appendingPathComponent(".pending-\(UUID())", isDirectory: true)
        do {
            guard try bytes(in: output.folder) <= budget else { return }
            try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: staging) }
            var manifest = Manifest(notes: notes)
            for layer in output.layers {
                try cancel.check()
                let copy = staging.appendingPathComponent(layer.filename)
                try fm.copyItem(at: output.url(for: layer), to: copy)
                manifest.digests[layer.filename] = try Self.digest(copy, cancel: cancel)
            }
            try JSONEncoder().encode(manifest).write(to: staging.appendingPathComponent("manifest.json"))
            try cancel.check()
            let entry = root.appendingPathComponent(key)
            try? fm.removeItem(at: entry)
            try fm.moveItem(at: staging, to: entry)
            try trim()
        } catch {
            // A full or unavailable cache must not discard a completed run.
            try cancel.check()
        }
    }

    private func bytes(in folder: URL) throws -> UInt64 {
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        return try files.reduce(0) { try $0 + UInt64($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
    }

    private func trim() throws {
        let entries = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
        func modified(_ entry: URL) -> Date {
            (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        var remaining = budget
        var slots = capacity
        for entry in entries.sorted(by: { modified($0) > modified($1) }) {
            let name = entry.lastPathComponent
            if name.hasPrefix(".pending-"), modified(entry).timeIntervalSinceNow < -86400 {
                try? fm.removeItem(at: entry)
            }
            guard name.count == 64, name.allSatisfy(\.isHexDigit) else { continue }
            let size = try bytes(in: entry)
            if slots == 0 || size > remaining { try? fm.removeItem(at: entry) }
            else { remaining -= size; slots -= 1 }
        }
    }
}

final class AIRestoration {
    private let fileCache = AIFileResultCache(root: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Seiza/FileResults", isDirectory: true))
    static let shared = AIRestoration()
    static var supported: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }
    struct Model: Decodable {
        let name, path, task, cardSha256: String
    }
    struct Catalog: Decodable {
        struct Entry: Decodable { let name: String }
        struct Latest: Decodable { let denoise: String? }
        let models: [Entry]
        let latest: Latest
    }
    private struct BlendReport: Decodable { let backend: String }
    private struct FileStamp: Equatable, Encodable {
        let path: String
        let inode, device, bytes: UInt64
        let modified: Date
        init(_ url: URL) throws {
            path = url.resolvingSymlinksInPath().path
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            device = (attrs[.systemNumber] as? NSNumber)?.uint64Value ?? 0
            bytes = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            modified = attrs[.modificationDate] as? Date ?? .distantPast
        }
    }
    private struct Key: Equatable {
        let source: FileStamp
        let files: [FileStamp]
        let model: String
        let backend, precision: String?
        let tile, device: Int?
        let region: AIRegion?
    }
    private final class Residual {
        let pointer: OpaquePointer
        let cost: Int
        init(_ pointer: OpaquePointer, cost: Int) { self.pointer = pointer; self.cost = cost }
        deinit { seiza_file_restoration_free(pointer) }
    }
    private let lock = NSLock()
    private let store: URL
    private var residuals: [(Key, Residual)] = []
    private var blend: (Key, AIProcessing, AILinearFile)?
    private var automaticModel: String?
    init(store: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Seiza/Models", isDirectory: true)) { self.store = store }

    private func native<T: Decodable>(_ type: T.Type, _ call: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> UnsafeMutablePointer<CChar>?) throws -> T {
        var error: UnsafeMutablePointer<CChar>?
        let result = call(&error)
        defer { seiza_string_free(result); seiza_string_free(error) }
        guard let result else { throw failure(error) }
        return try JSONDecoder().decode(type, from: Data(bytes: result, count: strlen(result)))
    }

    private func failure(_ error: UnsafeMutablePointer<CChar>?) -> Error {
        SeizaCoreError.message(error.map { String(cString: $0) } ?? "The model could not complete this operation.")
    }
    private func models(task: String = "denoise") throws -> [Model] {
        try native([Model].self) { seiza_model_list_json(store.path, $0) }.filter { $0.task == task }
    }
    func installed() throws -> [Model] { try lock.withLock { try models() } }
    func catalog() throws -> Catalog { try native(Catalog.self) { seiza_model_catalog_json(nil, $0) } }
    private func download(_ name: String?, progress: AICancellation? = nil) throws -> Model {
        let context = progress.map { Unmanaged.passUnretained($0).toOpaque() }
        return try withExtendedLifetime(progress) {
            try native(Model.self) { error in
                seiza_model_download_json(name, store.path, nil, { json, context in
                    guard let json, let context,
                          let event = try? JSONSerialization.jsonObject(with: Data(bytes: json, count: strlen(json))) as? [String: Any]
                    else { return }
                    let sink = Unmanaged<AICancellation>.fromOpaque(context).takeUnretainedValue()
                    if let bytes = event["downloaded"] as? Double, let total = event["total"] as? Double, total > 0 {
                        sink.report("Downloading model · " + (bytes / total).formatted(.percent.precision(.fractionLength(0))))
                    } else { sink.report("Preparing model…") }
                }, context, error)
            }
        }
    }
    func update(_ name: String?) throws -> Model {
        try lock.withLock { let result = try download(name); automaticModel = nil; return result }
    }
    func importBundle(_ url: URL) throws -> Model {
        try lock.withLock {
            let model = try native(Model.self) { seiza_model_install_json(url.path, store.path, $0) }
            automaticModel = nil
            return model
        }
    }
    private func runtimeLibrary() throws -> URL {
        guard let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("libonnxruntime.dylib"),
              FileManager.default.isReadableFile(atPath: url.path) else {
            throw SeizaCoreError.message("The bundled ONNX Runtime is missing. Reinstall Seiza.")
        }
        return url
    }
    func backends() throws -> [String] {
        struct Response: Decodable {
            struct Entry: Decodable { let backend: String; let unavailable: String? }
            let backends: [Entry]
        }
        let json = String(decoding: try JSONEncoder().encode(["library": runtimeLibrary().path]), as: UTF8.self)
        return try native(Response.self) { seiza_model_backends_json(json, $0) }
            .backends.filter { $0.unavailable == nil }.map(\.backend)
    }
    func remove(_ name: String) throws {
        try lock.withLock {
            var error: UnsafeMutablePointer<CChar>?
            defer { seiza_string_free(error) }
            guard seiza_model_remove(name, store.path, &error) else { throw failure(error) }
            automaticModel = nil
            residuals.removeAll()
            blend = nil
        }
    }
    func verify(_ name: String) throws {
        try lock.withLock {
            var error: UnsafeMutablePointer<CChar>?
            defer { seiza_string_free(error) }
            guard seiza_model_verify(name, store.path, &error) else { throw failure(error) }
        }
    }
    private func resolve(_ name: String?, progress: AICancellation?) throws -> Model {
        let installed = try models()
        if name == nil && automaticModel == nil {
            do { automaticModel = try catalog().latest.denoise }
            catch { guard let first = installed.first else { throw error }; automaticModel = first.name }
        }
        let requested = name ?? automaticModel
        return try installed.first { $0.name == requested } ?? download(requested, progress: progress)
    }

    // Configured by the desktop app. Extensions have no catalog bookmark.
    var resolveCatalog: () -> URL? = { nil }

    func prepareStack(_ source: URL, settings: AIProcessingStack, region: AIRegion? = nil,
                      cancel: AICancellation? = nil) throws -> AIPreparedImage {
        try settings.validate()
        let signal = cancel ?? AICancellation()
        try signal.check()
        let catalog = settings.starRemoval == nil ? nil : resolveCatalog()
        let accessing = catalog?.startAccessingSecurityScopedResource() ?? false
        defer { if accessing { catalog?.stopAccessingSecurityScopedResource() } }
        var url = source
        var results: [AIFileTool: AIFileResult] = [:]
        var notes: [String] = []
        for (stage, stageRegion) in settings.fileStages(region: region) {
            let (output, messages) = try processFile(url, settings: stage, catalogDirectory: catalog,
                                                     region: stageRegion, layer: settings.layer, cancel: signal)
            notes += messages
            results[stage.tool] = output
            url = output.url(for: stage.tool == .sharpen ? .sharpened : settings.layer)
        }
        let denoised = try settings.noise.map { try prepare(url, settings: $0, region: region, cancel: signal) }
        try signal.check()
        return AIPreparedImage(url: denoised?.url ?? url, results: results, denoised: denoised, notes: notes)
    }

    // A stretch drag, preview refinement or layer switch must not reopen a
    // model or recopy the whole layer set. Retain one working set per stage.
    private struct WorkingKey: Equatable {
        let source: FileStamp
        var settings: AIFileToolSettings
        let region: AIRegion?
        let card: String
        let files: [FileStamp]
        let dependencies: Data
    }
    private var working: [AIFileTool: (WorkingKey, AIFileResult, [String])] = [:]

    private func processFile(_ source: URL, settings: AIFileToolSettings, catalogDirectory: URL?,
                             region: AIRegion?, layer: AIFileLayer, cancel: AICancellation) throws -> (AIFileResult, [String]) {
        guard Self.supported else { throw SeizaCoreError.message("AI image processing requires Apple silicon.") }
        let tool = settings.tool
        let catalog = try (tool == .starless ? catalogDirectory : nil).map {
            try SeizaCore.catalogStatus(catalogDirectory: $0)
        }
        return try lock.withLock {
            try cancel.check()
            let stamp = try FileStamp(source)
            let selected = try models(task: tool.rawValue).first { $0.name == tool.modelName }
                ?? download(tool.modelName, progress: cancel)
            try cancel.check()
            guard selected.task == tool.rawValue else { throw SeizaCoreError.message("The installed model has the wrong task.") }
            let runtime = try runtimeLibrary()
            let starData = catalog?.starCatalog.available == true ? catalog?.starCatalog.path : nil
            let objects = catalog?.objects.available == true ? catalog?.objects.path : nil
            func dependencies() throws -> Data {
                let paths: [String?] = [runtime.path, starData, objects]
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                return try encoder.encode(paths.map { path in
                    try path.map { try FileStamp(URL(fileURLWithPath: $0)) }
                })
            }
            let inputs = try dependencies()
            let folder = URL(fileURLWithPath: selected.path)
            func modelFiles() throws -> [FileStamp] {
                try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    .filter { ["onnx", "json"].contains($0.pathExtension) }
                    .sorted { $0.path < $1.path }.map(FileStamp.init)
            }
            let identity = try WorkingKey(source: stamp, settings: settings, region: region, card: selected.cardSha256,
                                          files: modelFiles(), dependencies: inputs)
            if let (key, result, notes) = working[tool] {
                var requested = identity
                if tool == .starless, region != nil, layer.independentOfGalaxySplit {
                    // A split already computed for Starless or Galaxies also
                    // contains the exact stars and spikes for this rectangle.
                    requested.settings.galaxies = key.settings.galaxies
                }
                if key == requested {
                    try cancel.check()
                    return (result, notes)
                }
            }
            var openOptions = ["library": runtime.path]
            openOptions["backend"] = settings.backend
            let options = String(decoding: try JSONEncoder().encode(openOptions), as: UTF8.self)
            var error: UnsafeMutablePointer<CChar>?
            defer { seiza_string_free(error) }
            cancel.report("Opening \(selected.name)…")
            let handle = tool == .starless
                ? seiza_starless_model_open(selected.path, options, &error)
                : seiza_sharpen_model_open(selected.path, options, &error)
            guard let handle else { throw failure(error) }
            defer {
                if tool == .starless { seiza_starless_model_free(handle) }
                else { seiza_sharpen_model_free(handle) }
            }
            try cancel.check()
            let provider = tool == .starless
                ? seiza_starless_model_backend(handle, &error) : seiza_sharpen_model_backend(handle, &error)
            guard let provider else { throw failure(error) }
            defer { seiza_string_free(provider) }
            let tile = tool == .starless ? seiza_starless_model_tile(handle) : seiza_sharpen_model_tile(handle)
            func checkInputs() throws {
                try cancel.check()
                guard try stamp == FileStamp(source), try inputs == dependencies(), try identity.files == modelFiles() else {
                    throw SeizaCoreError.message("The source, catalog or runtime changed during processing. Try again.")
                }
            }
            // Rectangle previews are transient and never enter the full-image disk cache.
            let key: String?
            if region == nil {
                cancel.report("Checking cached FITS files…")
                key = try AIFileResultCache.key(sourceDigest: AIFileResultCache.digest(source, cancel: cancel),
                    fileExtension: source.pathExtension, settings: settings, card: selected.cardSha256,
                    version: String(cString: seiza_model_output_version()), backend: String(cString: provider),
                    tile: tile, dependencies: inputs)
            } else {
                key = nil
            }
            if let key, let cached = try fileCache.read(key, layers: settings.layers, cancel: cancel) {
                try checkInputs()
                cancel.report("Using cached FITS files.")
                working[tool] = (identity, cached.0, cached.1)
                return cached
            }
            let output = try AIFileResult(layers: settings.layers)
            let request = try settings.request(output: output, region: region, starData: starData, objects: objects)
            try checkInputs()
            let context = Unmanaged.passUnretained(cancel).toOpaque()
            let progress: SeizaModelProgressCallback = { channel, channels, tile, tiles, context in
                guard let context else { return }
                Unmanaged<AICancellation>.fromOpaque(context).takeUnretainedValue()
                    .report("Channel \(channel + 1) of \(channels) · tile \(tile) of \(tiles)")
            }
            struct Report: Decodable { let notes: [String]? }
            cancel.report(tool == .starless ? "Measuring and removing stars…" : "Measuring and sharpening stars…")
            let report = try withExtendedLifetime(cancel) {
                try native(Report.self) { errorOut in
                    if tool == .starless {
                        return seiza_starless_model_remove_stars_file(handle, source.path, request,
                            progress, cancel.signal, context, errorOut)
                    }
                    return seiza_sharpen_model_sharpen_file(handle, source.path, output.url(for: .sharpened).path, request,
                        progress, cancel.signal, context, errorOut)
                }
            }
            try checkInputs()
            if let key {
                try fileCache.store(key, output: output, notes: report.notes ?? [], cancel: cancel)
            }
            try checkInputs()
            working[tool] = (identity, output, report.notes ?? [])
            return (output, report.notes ?? [])
        }
    }

    /// Inference and model replacement are serialized. Blending a different strength reuses the residual.
    func prepare(_ source: URL, settings: AIProcessing, region: AIRegion? = nil, cancel: AICancellation? = nil) throws -> AILinearFile {
        guard Self.supported else { throw SeizaCoreError.message("AI noise reduction requires Apple silicon.") }
        try settings.validate()
        return try lock.withLock {
            try cancel?.check()
            let model = try resolve(settings.model, progress: cancel)
            let folder = URL(fileURLWithPath: model.path)
            func key() throws -> Key {
                let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    .filter { ["onnx", "json"].contains($0.pathExtension) }.sorted { $0.path < $1.path }
                return try Key(source: FileStamp(source), files: files.map(FileStamp.init), model: model.cardSha256,
                               backend: settings.backend, precision: settings.precision, tile: settings.tile,
                               device: settings.deviceId, region: region)
            }
            let initial = try key()
            try cancel?.check()
            if let blend, blend.0 == initial, blend.1 == settings { return blend.2 }
            let residual: Residual
            if let index = residuals.firstIndex(where: { $0.0 == initial }) {
                residual = residuals.remove(at: index).1
                residuals.append((initial, residual))
            } else {
                let library = try runtimeLibrary()
                var options: [String: Any] = ["library": library.path]
                options["backend"] = settings.backend
                options["precision"] = settings.precision
                options["tile"] = settings.tile
                options["deviceId"] = settings.deviceId
                let json = String(decoding: try JSONSerialization.data(withJSONObject: options), as: UTF8.self)
                var error: UnsafeMutablePointer<CChar>?
                defer { seiza_string_free(error) }
                guard let handle = seiza_noise_model_open(model.path, json, &error) else { throw failure(error) }
                defer { seiza_noise_model_free(handle) }
                try cancel?.check()
                let context = cancel.map { Unmanaged.passUnretained($0).toOpaque() }
                let progress: SeizaModelProgressCallback = { channel, channels, tile, tiles, context in
                    guard let context else { return }
                    Unmanaged<AICancellation>.fromOpaque(context).takeUnretainedValue()
                        .report("Channel " + String(channel + 1) + " of " + String(channels) +
                                " · Tile " + String(tile) + " of " + String(tiles))
                }
                let pointer: OpaquePointer?
                if let r = region {
                    pointer = seiza_noise_model_denoise_file_region(handle, source.path, r.x, r.y, r.width, r.height,
                                                                   progress, cancel?.signal, context, &error)
                } else {
                    pointer = seiza_noise_model_denoise_file(handle, source.path, false, progress, cancel?.signal, context, &error)
                }
                guard let pointer else { throw failure(error) }
                let maximum = 384 * 1024 * 1024
                let header = try? SeizaCore.readHeader(url: source).headers
                func axis(_ n: Int, fallback: Double) -> Double {
                    if case .number(let value) = header?["NAXIS" + String(n)], value > 0 { return value }
                    return fallback
                }
                let pixels = (region.map { Double($0.width) * Double($0.height) }
                    ?? (axis(1, fallback: .infinity) * axis(2, fallback: .infinity)))
                let cost = pixels * axis(3, fallback: 1) * 24
                residual = Residual(pointer, cost: Int(min(cost, Double(maximum + 1))))
                try cancel?.check()
                if residual.cost <= maximum {
                    while residuals.count >= 2 || residuals.reduce(0, { $0 + $1.1.cost }) + residual.cost > maximum {
                        residuals.removeFirst()
                    }
                    residuals.append((initial, residual))
                }
            }
            try cancel?.check()
            let file = AILinearFile()
            let h = Float(settings.high), l = Float(settings.low), s = Float(settings.scale)
            let _: BlendReport = try native(BlendReport.self) {
                if region != nil {
                    return seiza_file_restoration_write_preview_in_context(residual.pointer, source.path, file.url.path, h, l, s, $0)
                }
                return seiza_file_restoration_write(residual.pointer, file.url.path, nil, h, l, s, $0)
            }
            try cancel?.check()
            guard try initial == key() else { throw SeizaCoreError.message("The image or model changed during noise reduction. Try again.") }
            blend = (initial, settings, file)
            return file
        }
    }
}
