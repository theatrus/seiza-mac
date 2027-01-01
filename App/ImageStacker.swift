import AppKit
import Darwin
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum StackNormalizationMode: String, CaseIterable, Identifiable, Sendable {
    case none
    case global
    case local
    case localBackground = "local-background"

    var id: Self { self }

    var title: String {
        switch self {
        case .none: "None"
        case .global: "Global"
        case .local: "Local"
        case .localBackground: "Local Background"
        }
    }
}

enum StackRegistrationModel: String, CaseIterable, Identifiable, Sendable {
    case similarity, affine, quadratic
    var id: Self { self }
    var title: String {
        switch self {
        case .similarity: "Similarity (default)"
        case .affine: "Affine"
        case .quadratic: "Quadratic"
        }
    }
}

enum StackWeighting: String, CaseIterable, Identifiable, Sendable {
    case equal
    case inverseNoiseVariance = "inverse-noise-variance"
    var id: Self { self }
    var title: String { self == .equal ? "Equal (default)" : "Inverse noise variance" }
}

enum StackInterpolation: String, CaseIterable, Identifiable, Sendable {
    case bilinear, lanczos3
    var id: Self { self }
    var title: String { self == .bilinear ? "Bilinear (default)" : "Lanczos-3" }
}

enum StackDemosaic: String, CaseIterable, Identifiable, Sendable {
    case vng, mhc, bilinear
    var id: Self { self }
    var title: String {
        switch self {
        case .vng: "VNG (default)"
        case .mhc: "MHC"
        case .bilinear: "Bilinear"
        }
    }
}

enum StackCfaIntegration: String, CaseIterable, Identifiable, Sendable {
    case demosaic
    case bayerDrizzle = "bayer_drizzle"
    var id: Self { self }
    var title: String { self == .demosaic ? "Demosaic (default)" : "Bayer drizzle" }
}

enum StackRejectionMode: String, CaseIterable, Identifiable, Sendable {
    case none
    case deltaSigma

    var id: Self { self }

    var title: String {
        switch self {
        case .none: "None"
        case .deltaSigma: "Delta Sigma"
        }
    }
}

enum StackCalibrationSource: String, CaseIterable, Identifiable, Sendable {
    case masters
    case automatic

    var id: Self { self }

    var title: String {
        switch self {
        case .masters: "None or Existing Masters"
        case .automatic: "Calibration Files"
        }
    }
}

enum StackCanvasMode: String, CaseIterable, Identifiable, Sendable {
    case fixed, expanded
    var id: String { rawValue }
    var title: String { self == .fixed ? "Fixed Reference" : "Expanded Mosaic" }
}

enum MosaicCanvasBudget {
    /// A shared canvas keeps the finished filter's stack open while the next
    /// filter is placed on its grid, so half a canvas more is budgeted.
    static func automaticLimit(availableBytes: UInt64, sharedCanvas: Bool = false) throws -> Int {
        let limit = (availableBytes - availableBytes / 4) / (sharedCanvas ? 60_000_000 : 40_000_000)
        guard limit > 0 else {
            throw ImageStackError.core("Too little memory is available to plan a mosaic. Free memory and try again.")
        }
        return Int(min(limit, 1_024))
    }

    static func currentLimit(sharedCanvas: Bool = false) throws -> Int {
        let host = mach_host_self()
        defer { _ = mach_port_deallocate(mach_task_self_, host) }
        var memory = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &memory) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else {
            throw ImageStackError.core("Could not check available memory. Set a manual canvas limit under Registration and Canvas Limits.")
        }
        // Inactive pages can be reclaimed under pressure. The free count includes speculative pages.
        let availablePages = UInt64(memory.free_count) + UInt64(memory.inactive_count)
        return try automaticLimit(availableBytes: availablePages * UInt64(vm_kernel_page_size), sharedCanvas: sharedCanvas)
    }
}

enum StackingPreferences {
    static func gpuBudgetMiB(in defaults: UserDefaults = .standard) -> Int {
        min(1_048_576, max(0, defaults.integer(forKey: "gpuPlanningBudgetMiB")))
    }
    static func usesGPU(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: "useGpuForStacking") as? Bool ?? true
    }
}

struct ImageStackOptions: Equatable, Sendable {
    var useGPU = true
    var gpuBudgetMiB = 0
    var canvasMode = StackCanvasMode.fixed
    // An automatic limit is resolved as each expanded mosaic is planned.
    var maximumCanvasMegasamples: Int?
    var learnsMosaicDefects = true
    /// Fixed-reference stacks only. Not part of `jsonData`, so live checkpoints stay resumable.
    var learnsFixedDefects = false
    var matchesMosaicBackgrounds = false
    var correctsMosaicGradient = false

    /// Selects the stacking mode. Its default overlap comes with it until the user sets their own.
    mutating func selectCanvasMode(_ mode: StackCanvasMode, keepingOverlap: Bool) {
        canvasMode = mode
        if !keepingOverlap { minimumOverlap = mode == .expanded ? 0.05 : 0.60 }
    }

    var supportsMosaicBackgroundMatching: Bool {
        canvasMode == .expanded && removesTransients
            && (normalization == .global || normalization == .localBackground)
    }

    var appliesMosaicBackgroundMatching: Bool { matchesMosaicBackgrounds && normalization != .none }

    var normalization = StackNormalizationMode.global
    var localTileSize = 256
    var rejection = StackRejectionMode.deltaSigma
    var sigmaLow = 3.0
    var sigmaHigh = 3.0
    var rejectionWarmup = 5
    var maximumRegistrationRMS = 2.0
    var maximumDriftPixels = 256.0
    var maximumDriftFraction = 0.15
    var minimumOverlap = 0.60
    var registrationModel = StackRegistrationModel.similarity
    var weighting = StackWeighting.equal
    var minimumWeight = 0.05
    var maximumWeight = 20.0
    var interpolation = StackInterpolation.bilinear
    var demosaic = StackDemosaic.vng
    var cfaIntegration = StackCfaIntegration.demosaic
    var suppressesHotPixels = false
    var cosmeticLowSigma = 16.0
    var cosmeticHighSigma = 16.0

    var usesLocalTiles: Bool { normalization == .local || normalization == .localBackground }
    /// Integrate every accepted frame again after stacking, with
    /// leave-one-out rejection, to remove trails that live rejection kept in
    /// the first frames. Not part of `jsonData`: it does not change how the
    /// native stacker is configured, so live checkpoints stay resumable.
    var removesTransients = true

    /// Sigma limits for the reintegration pass; zero takes the core default.
    var reintegrationSigmas: (low: Double, high: Double) {
        rejection == .deltaSigma ? (sigmaLow, sigmaHigh) : (0, 0)
    }

    var validationMessage: String? {
        if !(0...1_048_576).contains(gpuBudgetMiB) {
            return "GPU planning budget must be 0 (automatic) through 1048576 MiB."
        }
        if canvasMode == .expanded, normalization == .local {
            return "Expanded mosaics require local-background, global, or no normalization."
        }
        if matchesMosaicBackgrounds && !supportsMosaicBackgroundMatching {
            return "Matching backgrounds requires an expanded mosaic, Global or Local background normalization, and final transient removal."
        }
        if correctsMosaicGradient && !matchesMosaicBackgrounds {
            return "Correcting broad edge gradients requires matching panel backgrounds."
        }
        if let maximumCanvasMegasamples, !(1...4096).contains(maximumCanvasMegasamples) {
            return "Canvas limit must be between 1 and 4096 million samples."
        }
        if canvasMode == .expanded, cfaIntegration == .bayerDrizzle {
            return "Bayer drizzle is unavailable on expanded canvases."
        }
        if usesLocalTiles, localTileSize < 16 {
            return "Local normalization tiles must be at least 16 pixels wide."
        }
        if rejection == .deltaSigma {
            guard Self.isPositiveNativeFloat(sigmaLow), Self.isPositiveNativeFloat(sigmaHigh) else {
                return "Sigma thresholds must be positive numbers."
            }
            guard rejectionWarmup >= 2 else {
                return "Rejection warmup must include at least two frames."
            }
        }
        guard maximumRegistrationRMS.isFinite, maximumRegistrationRMS > 0 else {
            return "Maximum registration RMS must be positive."
        }
        guard maximumDriftPixels.isFinite, maximumDriftPixels > 0 else {
            return "Maximum drift must be positive."
        }
        guard maximumDriftFraction.isFinite, (0...1).contains(maximumDriftFraction) else {
            return "Maximum drift fraction must be between 0 and 1."
        }
        guard minimumOverlap.isFinite, (0...1).contains(minimumOverlap) else {
            return "Minimum overlap must be between 0 and 1."
        }
        if weighting == .inverseNoiseVariance,
            !(Self.isPositiveNativeFloat(minimumWeight) && minimumWeight <= 1
                && Self.isPositiveNativeFloat(maximumWeight) && maximumWeight >= 1) {
            return "Frame weights must satisfy 0 < minimum ≤ 1 ≤ maximum."
        }
        if suppressesHotPixels,
            !(Self.isPositiveNativeFloat(cosmeticLowSigma)
                && Self.isPositiveNativeFloat(cosmeticHighSigma)) {
            return "Hot/dead pixel thresholds must be positive finite numbers."
        }
        return nil
    }

    /// GPU policy changes execution, not checkpoint processing compatibility.
    static func savedUsesGPU(_ json: String) throws -> Bool {
        _ = try processingIdentity(json)
        let value = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        return (value["gpu"] as? [String: Any])?["enabled"] as? Bool ?? true
    }

    var gpuJSON: String {
        get throws {
            if let message = validationMessage { throw ImageStackError.invalidRequest(message) }
            var gpu: [String: Any] = ["enabled": useGPU]
            if gpuBudgetMiB > 0 { gpu["memory_bytes"] = gpuBudgetMiB * 1_048_576 }
            return String(decoding: try JSONSerialization.data(withJSONObject: gpu, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    func applyingGPU(to saved: String) throws -> String {
        _ = try Self.processingIdentity(saved)
        var value = try JSONSerialization.jsonObject(with: Data(saved.utf8)) as! [String: Any]
        value["gpu"] = try JSONSerialization.jsonObject(with: Data(gpuJSON.utf8))
        return String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    /// Core 0.73.3 panics when it places lights of a megasample or more while
    /// any stack accumulates on the GPU: the prepared pixels stay there. Stacks
    /// on a shared canvas accumulate in main memory; the GPU still detects,
    /// resamples and integrates.
    static func accumulatingInMemory(_ json: String) throws -> String {
        guard var value = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw ImageStackError.core("Could not encode stacking options.")
        }
        var gpu = value["gpu"] as? [String: Any] ?? ["enabled": true]
        gpu["accumulator"] = false
        value["gpu"] = gpu
        return String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    private static func processingIdentity(_ json: String) throws -> Data {
        guard var value = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw ImageStackError.invalidRequest("Invalid saved stack options.")
        }
        if let gpuValue = value["gpu"] {
            guard let gpu = gpuValue as? [String: Any],
                gpu.allSatisfy({ key, value in
                    if ["enabled", "trace", "defects", "debayer", "detection", "resampling", "accumulator", "integration"].contains(key) {
                        return CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
                    }
                    if ["memory_bytes", "concurrency"].contains(key), let n = value as? NSNumber,
                        CFGetTypeID(n) != CFBooleanGetTypeID() {
                        return n.doubleValue.isFinite && n.doubleValue > 0 && n.doubleValue.rounded() == n.doubleValue
                            && n.doubleValue < (key == "concurrency" ? 4_294_967_296 : 18_446_744_073_709_551_616)
                    }
                    return false
                }) else {
                throw ImageStackError.invalidRequest("Invalid saved GPU policy.")
            }
        }
        value.removeValue(forKey: "gpu")
        return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    static func sameProcessingOptions(_ lhs: String, _ rhs: String) -> Bool {
        guard let a = try? processingIdentity(lhs), let b = try? processingIdentity(rhs) else { return false }
        return a == b
    }

    private static func isPositiveNativeFloat(_ value: Double) -> Bool {
        value.isFinite && Float(value).isFinite && Float(value) > 0
    }

    var jsonData: Data {
        get throws {
            if let message = validationMessage { throw ImageStackError.invalidRequest(message) }
            let payload = StackOptionsPayload(options: self)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(payload)
        }
    }
}

private struct StackOptionsPayload: Encodable {
    let gpu: GPUPayload?
    struct GPUPayload: Encodable { let enabled: Bool; let memory_bytes: Int? }
    let registration: RegistrationPayload
    let normalization: NormalizationPayload
    let rejection: RejectionPayload
    let acceptance: AcceptancePayload
    let cosmetic: CosmeticPayload?
    let weighting: WeightingPayload?
    let interpolation: String?
    let demosaic: String?
    let cfaIntegration: String?
    let matchMosaicBackgrounds: Bool?
    let correctMosaicGradient: Bool?

    enum CodingKeys: String, CodingKey {
        case gpu, registration, normalization, rejection, acceptance, cosmetic, weighting
        case interpolation, demosaic, matchMosaicBackgrounds, correctMosaicGradient
        case cfaIntegration = "cfa_integration"
    }

    init(options: ImageStackOptions) {
        matchMosaicBackgrounds = options.matchesMosaicBackgrounds ? true : nil
        correctMosaicGradient = options.correctsMosaicGradient ? true : nil
        gpu = options.useGPU && options.gpuBudgetMiB == 0 ? nil : GPUPayload(enabled: options.useGPU, memory_bytes: options.gpuBudgetMiB == 0 ? nil : options.gpuBudgetMiB * 1_048_576)
        registration = RegistrationPayload(
            maximumDriftPixels: options.maximumDriftPixels,
            maximumDriftFraction: options.maximumDriftFraction,
            model: options.registrationModel == .similarity ? nil : options.registrationModel.rawValue
        )
        normalization = NormalizationPayload(options: options)
        rejection = RejectionPayload(options: options)
        acceptance = AcceptancePayload(
            maximumRegistrationRMS: options.maximumRegistrationRMS,
            minimumOverlap: options.minimumOverlap
        )
        cosmetic = options.suppressesHotPixels
            ? CosmeticPayload(low_sigma: options.cosmeticLowSigma, high_sigma: options.cosmeticHighSigma) : nil
        weighting = options.weighting == .equal ? nil : WeightingPayload(
            mode: options.weighting.rawValue, minimum_weight: options.minimumWeight,
            maximum_weight: options.maximumWeight)
        interpolation = options.interpolation == .bilinear ? nil : options.interpolation.rawValue
        demosaic = options.demosaic == .vng ? nil : options.demosaic.rawValue
        cfaIntegration = options.cfaIntegration == .demosaic ? nil : options.cfaIntegration.rawValue
    }

    struct CosmeticPayload: Encodable {
        let low_sigma: Double
        let high_sigma: Double
    }

    struct WeightingPayload: Encodable {
        let mode: String
        let minimum_weight: Double
        let maximum_weight: Double
    }

    struct RegistrationPayload: Encodable {
        let maximumDriftPixels: Double
        let maximumDriftFraction: Double
        let model: String?

        enum CodingKeys: String, CodingKey {
            case maximumDriftPixels = "maximum_drift_pixels"
            case maximumDriftFraction = "maximum_drift_fraction"
            case model
        }
    }

    struct NormalizationPayload: Encodable {
        let mode: String
        let options: LocalOptions?

        init(options stackOptions: ImageStackOptions) {
            mode = stackOptions.normalization.rawValue
            options = stackOptions.usesLocalTiles
                ? LocalOptions(tileSize: stackOptions.localTileSize)
                : nil
        }

        struct LocalOptions: Encodable {
            let tileSize: Int

            enum CodingKeys: String, CodingKey {
                case tileSize = "tile_size"
            }
        }
    }

    struct RejectionPayload: Encodable {
        let mode: String
        let options: DeltaSigmaPayload?

        init(options stackOptions: ImageStackOptions) {
            switch stackOptions.rejection {
            case .none:
                mode = "none"
                options = nil
            case .deltaSigma:
                mode = "delta-sigma"
                options = DeltaSigmaPayload(
                    lowSigma: stackOptions.sigmaLow,
                    highSigma: stackOptions.sigmaHigh,
                    warmupSamples: stackOptions.rejectionWarmup,
                    minimumSigma: 1.0e-6
                )
            }
        }

        struct DeltaSigmaPayload: Encodable {
            let lowSigma: Double
            let highSigma: Double
            let warmupSamples: Int
            let minimumSigma: Double

            enum CodingKeys: String, CodingKey {
                case lowSigma = "low_sigma"
                case highSigma = "high_sigma"
                case warmupSamples = "warmup_samples"
                case minimumSigma = "minimum_sigma"
            }
        }
    }

    struct AcceptancePayload: Encodable {
        let maximumRegistrationRMS: Double
        let minimumOverlap: Double

        enum CodingKeys: String, CodingKey {
            case maximumRegistrationRMS = "maximum_registration_rms_pixels"
            case minimumOverlap = "minimum_overlap_fraction"
        }
    }
}

/// Shared controls for directory and live stacks. Every choice is opt-in.
struct StackProcessingOptionsView: View {
    @Binding var options: ImageStackOptions

    var body: some View {
        DisclosureGroup("Registration and processing") {
            Picker("Registration model", selection: $options.registrationModel) {
                ForEach(StackRegistrationModel.allCases) { Text($0.title).tag($0) }
            }
            Text("Similarity fits shift, rotation, and scale. Affine adds shear; quadratic can fit lens distortion. Too few matched stars falls back to similarity.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Frame weights", selection: $options.weighting) {
                ForEach(StackWeighting.allCases) { Text($0.title).tag($0) }
            }
            if options.weighting == .inverseNoiseVariance {
                TextField("Minimum weight", value: $options.minimumWeight, format: .number)
                TextField("Maximum weight", value: $options.maximumWeight, format: .number)
                Text("Give less weight to noisier frames. The reference has weight 1.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Interpolation", selection: $options.interpolation) {
                ForEach(StackInterpolation.allCases) { Text($0.title).tag($0) }
            }
            Text("Lanczos-3 can keep stars sharper, but takes longer and may ring near bright edges.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Bayer integration", selection: $options.cfaIntegration) {
                ForEach(StackCfaIntegration.allCases) { Text($0.title).tag($0) }
            }
            if options.cfaIntegration == .bayerDrizzle {
                Text("Bayer drizzle needs well-dithered frames to fill each color channel. It does not enlarge the output. Mono and RGB frames use normal integration.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Bayer demosaic", selection: $options.demosaic) {
                ForEach(StackDemosaic.allCases) { Text($0.title).tag($0) }
            }
            Text("Bayer frames only. VNG keeps star colors even; MHC is sharper but may ring; bilinear is faster and softer. Drizzle still uses demosaicing for registration and normalization.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Suppress hot and dead pixels", isOn: $options.suppressesHotPixels)
            if options.suppressesHotPixels {
                TextField("Low sigma", value: $options.cosmeticLowSigma, format: .number)
                TextField("High sigma", value: $options.cosmeticHighSigma, format: .number)
                Text("Replace isolated outlier pixels after calibration and before demosaicing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct StackReferenceSelection: Decodable, Sendable {
    struct Score: Decodable, Sendable {
        let stars: Int
        let medianStarArea: Double
        let background: Double
        let backgroundVariation: Double
        let score: Double
    }
    let schemaVersion: Int
    let referenceIndex: Int
    let referencePath: String
    let scores: [Score?]
    /// Optional for decoding older saved/test responses; the pinned core supplies it.
    let ranking: [Int]?

    var candidateIndices: [Int] { Array((ranking ?? [referenceIndex]).prefix(5)) }

    func validate(paths: [String]) throws {
        guard schemaVersion == 1, scores.count == paths.count,
            paths.indices.contains(referenceIndex), paths[referenceIndex] == referencePath,
            scores[referenceIndex] != nil,
            scores.compactMap({ $0 }).allSatisfy({
                $0.stars >= 0 && $0.medianStarArea.isFinite && $0.medianStarArea > 0
                    && $0.background.isFinite && $0.backgroundVariation.isFinite
                    && $0.backgroundVariation >= 0 && $0.score.isFinite && $0.score > 0
            })
        else { throw ImageStackError.core("Seiza returned an invalid reference selection.") }
        if let ranking {
            let scored = Set(scores.indices.filter { scores[$0] != nil })
            guard ranking.first == referenceIndex, Set(ranking) == scored,
                ranking.count == scored.count else {
                throw ImageStackError.core("Seiza returned an invalid reference ranking.")
            }
        }
    }
}

/// Validated result of trying ranked channel lights against one alignment image.
struct StackChannelReferenceSelection: Decodable, Sendable {
    struct Skipped: Decodable, Sendable {
        let index: Int
        let path: String
        let reason: String
    }
    let schemaVersion: Int
    let channelReferenceIndex: Int
    let channelReferencePath: String
    let skipped: [Skipped]

    func validate(paths: [String]) throws {
        guard schemaVersion == 1, paths.indices.contains(channelReferenceIndex),
            paths[channelReferenceIndex] == channelReferencePath,
            skipped.map(\.index) == Array(0..<channelReferenceIndex),
            skipped.allSatisfy({ paths[$0.index] == $0.path && !$0.reason.isEmpty })
        else { throw ImageStackError.core("Seiza returned an invalid channel reference selection.") }
    }

    var summary: String {
        var text = "Channel reference: \(URL(fileURLWithPath: channelReferencePath).lastPathComponent)."
        for item in skipped {
            text += " Skipped \(URL(fileURLWithPath: item.path).lastPathComponent): \(item.reason)"
        }
        return text
    }
}

/// Both drivers share ownership and response validation at the C boundary.
/// The caller owns the returned handle. An external alignment image opens an
/// empty accumulator; its selected channel light must be pushed first.
enum StackNativeOpener {
    static func learnDefects(
        paths: [String], options: ImageStackOptions, calibration: ImageStackCalibration,
        cancellation: ImageStackCancellation
    ) throws -> (optionsJSON: String, note: String) {
        if cancellation.isCancelled { throw CancellationError() }
        let sources = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
        let detectionOptions = """
            {"sigma":5,"persistence":0.6,"maximum_frames":16,"gpu":\(try options.gpuJSON)}
            """
        var error: UnsafeMutablePointer<CChar>?
        defer { if let error { seiza_string_free(error) } }
        let response = sources.withCString { sources in
            withOptionalCString(calibration.bias?.path) { bias in
                withOptionalCString(calibration.flat?.path) { flat in
                    detectionOptions.withCString {
                        seiza_stack_detect_defects_json(sources, bias, nil, flat, 0, $0, &error)
                    }
                }
            }
        }
        defer { if let response { seiza_string_free(response) } }
        if cancellation.isCancelled { throw CancellationError() }
        guard let response else {
            throw ImageStackError.core(CalibrationService.takeOwnedError(&error, fallback: "Could not learn sensor defects."))
        }
        let data = Data(bytes: response, count: strlen(response))
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defects = result["defects"] as? [String: Any],
              let frames = defects["frames"] as? Int, let pixels = defects["pixels"] as? [Any] else {
            throw ImageStackError.core("Seiza returned an invalid sensor defect map.")
        }
        guard frames >= 3 else {
            throw ImageStackError.invalidRequest("Fewer than three compatible lights could be read for defect learning.")
        }
        guard var prepared = try JSONSerialization.jsonObject(with: options.jsonData) as? [String: Any] else {
            throw ImageStackError.core("Could not encode stacking options.")
        }
        prepared["defects"] = defects
        let json = try JSONSerialization.data(withJSONObject: prepared, options: [.sortedKeys])
        return (String(decoding: json, as: UTF8.self), "Learned \(pixels.count) sensor defects from \(frames) lights.")
    }

    static func openExpanded(
        paths: [String], optionsJSON: String, calibration: ImageStackCalibration,
        maximumMegasamples manualLimit: Int?, cancellation: ImageStackCancellation,
        libraryPlan: LibraryPreparedPlan? = nil
    ) throws -> PlannedMosaic {
        guard paths.count >= 2 else {
            throw ImageStackError.invalidRequest("Choose at least two mosaic lights.")
        }
        guard Set(paths).count == paths.count else {
            throw ImageStackError.invalidRequest("Mosaic lights must be distinct.")
        }
        if cancellation.isCancelled { throw CancellationError() }
        let maximumMegasamples = try manualLimit ?? MosaicCanvasBudget.currentLimit()
        guard (1...4096).contains(maximumMegasamples) else {
            throw ImageStackError.invalidRequest("Canvas limit must be between 1 and 4096 million samples.")
        }
        let pathsJSON = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
        var error: UnsafeMutablePointer<CChar>?
        defer { if let error { seiza_string_free(error) } }
        let handle: OpaquePointer?
        if let libraryPlan {
            let sessionsJSON = String(decoding: try JSONEncoder().encode(libraryPlan.review.fileSessions), as: UTF8.self)
            let assignments = try paths.map { libraryPlan.review.assignments[try libraryPlan.index($0)] }
            let assignmentsJSON = String(decoding: try JSONEncoder().encode(assignments), as: UTF8.self)
            handle = pathsJSON.withCString { paths in sessionsJSON.withCString { sessions in
                assignmentsJSON.withCString { assignments in optionsJSON.withCString { options in
                    seiza_live_stacker_open_fits_expanding_sessions(paths, sessions, assignments, options,
                        maximumMegasamples, cancellation.nativeSignal?.pointer, &error)
                } }
            } }
        } else {
        handle = withOptionalCString(calibration.bias?.path) { bias in
            withOptionalCString(calibration.dark?.path) { dark in
                withOptionalCString(calibration.flat?.path) { flat in
                    pathsJSON.withCString { paths in
                        optionsJSON.withCString { options in
                            seiza_live_stacker_open_fits_expanding(paths, bias, dark, flat,
                                calibration.overridesDarkExposure ? calibration.darkExposureSeconds : 0,
                                options, maximumMegasamples, cancellation.nativeSignal?.pointer, &error)
                        }
                    }
                }
            }
        }
        }
        return try adoptPlannedCanvas(handle, error: &error, cancellation: cancellation)
    }

    /// Plans one canvas over every filter's lights and starts an empty stack
    /// for the first of them. Its first light anchors the geometry. Other
    /// filters join with `openOnCanvas`.
    static func openJointCanvas(
        channels: [MosaicCanvasChannel], optionsJSON: String, matchesBackgrounds: Bool,
        maximumMegasamples manualLimit: Int?, cancellation: ImageStackCancellation
    ) throws -> PlannedMosaic {
        let paths = channels.flatMap(\.paths)
        guard !channels.isEmpty, channels.allSatisfy({ !$0.paths.isEmpty }) else {
            throw ImageStackError.invalidRequest("Every filter on a shared canvas needs lights.")
        }
        guard Set(paths).count == paths.count else {
            throw ImageStackError.invalidRequest("Mosaic lights must be distinct across filters.")
        }
        if cancellation.isCancelled { throw CancellationError() }
        let maximumMegasamples = try manualLimit ?? MosaicCanvasBudget.currentLimit(sharedCanvas: channels.count > 1)
        guard (1...4096).contains(maximumMegasamples) else {
            throw ImageStackError.invalidRequest("Canvas limit must be between 1 and 4096 million samples.")
        }
        let channelsJSON = String(decoding: try JSONEncoder().encode(channels), as: UTF8.self)
        let configuration = try ImageStackOptions.accumulatingInMemory(optionsJSON)
        var error: UnsafeMutablePointer<CChar>?
        defer { if let error { seiza_string_free(error) } }
        let handle = channelsJSON.withCString { channels in
            configuration.withCString { options in
                seiza_live_stacker_open_fits_joint_canvas(channels, 0, options,
                    maximumMegasamples, cancellation.nativeSignal?.pointer, &error)
            }
        }
        return try adoptPlannedCanvas(handle, error: &error, cancellation: cancellation,
            sharedCanvasMatchesBackgrounds: matchesBackgrounds)
    }

    /// Starts an empty stack for another filter on `source`'s canvas. The grid,
    /// panel geometry and lens correction are reused and never grow; nothing
    /// integrated there is copied. The first light anchors the new filter's
    /// brightness and must register, or the open fails.
    static func openOnCanvas(
        _ source: MosaicCanvasSource, paths: [String], optionsJSON: String, calibration: ImageStackCalibration,
        matchesBackgrounds: Bool, cancellation: ImageStackCancellation
    ) throws -> PlannedMosaic {
        guard paths.count >= 2 else {
            throw ImageStackError.invalidRequest("Choose at least two mosaic lights.")
        }
        guard Set(paths).count == paths.count else {
            throw ImageStackError.invalidRequest("Mosaic lights must be distinct.")
        }
        if cancellation.isCancelled { throw CancellationError() }
        let pathsJSON = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
        let configuration = try ImageStackOptions.accumulatingInMemory(optionsJSON)
        var error: UnsafeMutablePointer<CChar>?
        defer { if let error { seiza_string_free(error) } }
        let handle = withOptionalCString(calibration.bias?.path) { bias in
            withOptionalCString(calibration.dark?.path) { dark in
                withOptionalCString(calibration.flat?.path) { flat in
                    pathsJSON.withCString { paths in
                        configuration.withCString { options in
                            seiza_live_stacker_open_fits_on_canvas(source.handle, paths, bias, dark, flat,
                                calibration.overridesDarkExposure ? calibration.darkExposureSeconds : 0,
                                options, cancellation.nativeSignal?.pointer, &error)
                        }
                    }
                }
            }
        }
        return try adoptPlannedCanvas(handle, error: &error, cancellation: cancellation,
            sharedCanvasMatchesBackgrounds: matchesBackgrounds, inheritedNotes: source.nativeNoteCount)
    }

    /// The notes that apply to a stack: those of its canvas and its own, but
    /// not the count of lights the filter before it could not place.
    static func ownNotes(_ native: [String], inherited: Int) -> (notes: [String], unplaced: Int) {
        var unplaced = 0
        var notes: [String] = []
        for (index, note) in native.enumerated() {
            if let end = note.range(of: " channel lights could not register or normalize on the shared canvas")?.lowerBound {
                if index < inherited { continue }
                if let count = Int(note[..<end]) { unplaced = count }
            }
            notes.append(note)
        }
        return (notes, unplaced)
    }

    /// Wraps a freshly planned, still empty expanded stack, or releases it.
    ///
    /// A shared canvas is planned without normalization, so the planner always
    /// notes that panel background matching is off. The filter stacked on it
    /// applies its own setting; the note goes when that setting is on.
    /// `inheritedNotes` counts the native notes that came from the source stack.
    private static func adoptPlannedCanvas(
        _ handle: OpaquePointer?, error: inout UnsafeMutablePointer<CChar>?, cancellation: ImageStackCancellation,
        sharedCanvasMatchesBackgrounds: Bool = false, inheritedNotes: Int = 0
    ) throws -> PlannedMosaic {
        // Take ownership before observing cancellation: even cancelled opens may return a handle.
        guard let handle else {
            if cancellation.isCancelled { throw CancellationError() }
            throw ImageStackError.core(CalibrationService.takeOwnedError(&error, fallback: "Could not plan the mosaic canvas."))
        }
        do {
            if cancellation.isCancelled { throw CancellationError() }
            guard seiza_live_stacker_accepted_frames(handle) == 0,
                seiza_live_stacker_rejected_frames(handle) == 0 else {
                throw ImageStackError.core("The mosaic plan was not empty.")
            }
            func readJSON(_ call: (OpaquePointer, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> UnsafeMutablePointer<CChar>?) throws -> Data {
                var localError: UnsafeMutablePointer<CChar>?
                defer { if let localError { seiza_string_free(localError) } }
                guard let value = call(handle, &localError) else {
                    throw ImageStackError.core(CalibrationService.takeOwnedError(&localError, fallback: "Could not read mosaic planning notes."))
                }
                defer { seiza_string_free(value) }
                return Data(bytes: value, count: strlen(value))
            }
            let native = try JSONDecoder().decode([String].self,
                from: readJSON(seiza_live_stacker_expansion_planning_notes_json))
            var (notes, unplaced) = ownNotes(native, inherited: inheritedNotes)
            if sharedCanvasMatchesBackgrounds {
                notes.removeAll { $0.hasPrefix("Panel background matching is off") }
            }
            let lens = try JSONSerialization.jsonObject(with: readJSON(seiza_live_stacker_expanded_lens_json), options: [.fragmentsAllowed])
            var note = "Expanded mosaic canvas: \(seiza_live_stacker_width(handle)) × \(seiza_live_stacker_height(handle)), \(seiza_live_stacker_channels(handle)) channel(s)."
            if let lens = lens as? [String: Any], let shift = lens["largestShiftPixels"] as? Double {
                note += String(format: " Lens correction: %.2f sensor pixels maximum shift.", shift)
            }
            if !notes.isEmpty { note += " " + notes.joined(separator: " ") }
            return PlannedMosaic(handle: handle, note: note, planningNotes: notes, unplacedOnSharedCanvas: unplaced,
                nativeNoteCount: native.count, sensorRegions: MosaicResidualCell.readGrid(lens))
        } catch {
            seiza_live_stacker_free(handle)
            throw error
        }
    }

    static func open(
        candidates: [String], referenceImagePath: String?,
        optionsJSON: String, calibration: ImageStackCalibration
    ) throws -> (handle: OpaquePointer, selection: StackChannelReferenceSelection?) {
        guard let first = candidates.first else {
            throw ImageStackError.invalidRequest("Choose a channel reference light.")
        }
        let pathsJSON = String(decoding: try JSONEncoder().encode(candidates), as: UTF8.self)
        var error: UnsafeMutablePointer<CChar>?
        var selectionJSON: UnsafeMutablePointer<CChar>?
        defer {
            if let error { seiza_string_free(error) }
            if let selectionJSON { seiza_string_free(selectionJSON) }
        }
        let handle = withOptionalCString(calibration.bias?.path) { bias in
            withOptionalCString(calibration.dark?.path) { dark in
                withOptionalCString(calibration.flat?.path) { flat in
                    optionsJSON.withCString { options in
                        let exposure = calibration.overridesDarkExposure ? calibration.darkExposureSeconds : 0
                        if let referenceImagePath {
                            return referenceImagePath.withCString { image in
                                pathsJSON.withCString { paths in
                                    seiza_live_stacker_open_fits_with_reference_image_candidates(
                                        image, paths, bias, dark, flat, exposure, options, &selectionJSON, &error)
                                }
                            }
                        }
                        return first.withCString {
                            seiza_live_stacker_open_fits($0, bias, dark, flat, exposure, options, &error)
                        }
                    }
                }
            }
        }
        guard let handle else {
            throw ImageStackError.core(CalibrationService.takeOwnedError(
                &error, fallback: "The reference could not be opened."))
        }
        do {
            var selection: StackChannelReferenceSelection?
            if referenceImagePath != nil {
                guard let selectionJSON else {
                    throw ImageStackError.core("The channel reference selection is missing.")
                }
                selection = try JSONDecoder().decode(StackChannelReferenceSelection.self,
                    from: Data(bytes: selectionJSON, count: strlen(selectionJSON)))
                try selection?.validate(paths: candidates)
            }
            let expectedCount: UInt = referenceImagePath == nil ? 1 : 0
            guard seiza_live_stacker_accepted_frames(handle) == expectedCount else {
                throw ImageStackError.core("The reference opened with unexpected frame counts.")
            }
            return (handle, selection)
        } catch {
            seiza_live_stacker_free(handle)
            throw error
        }
    }
}

enum StackInputProtection {
    static func referenceIdentity(_ path: String?) -> String? {
        path.map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path }
    }

    /// Include symlinks and hard links: writing through an atomic staging file
    /// must not bypass native source protection for the final destination.
    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        if LiveStackPath.equals(a.resolvingSymlinksInPath().path, b.resolvingSymlinksInPath().path) {
            return true
        }
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        if let left = try? a.resourceValues(forKeys: keys).fileResourceIdentifier as? NSObject,
            let right = try? b.resourceValues(forKeys: keys).fileResourceIdentifier as? NSObject {
            return left.isEqual(right)
        }
        return false
    }

    static func validate(output: URL, sources: [URL]) throws {
        guard !sources.contains(where: { sameFile(output, $0) }) else {
            throw ImageStackError.invalidRequest(
                "Choose an output file that is not a light, calibration master, or alignment image.")
        }
    }
}

enum StackReferenceSelector {
    static func mosaicOrder(_ urls: [URL], centeringSolvedPanels: Bool = false) throws -> [URL] {
        if centeringSolvedPanels {
            var panels = urls.sorted { $0.path < $1.path }
            if try StackInputService.chooseCentralPanel(in: &panels) { return panels }
        }
        let request = String(decoding: try JSONEncoder().encode(urls.map(\.path)), as: UTF8.self)
        var error: UnsafeMutablePointer<CChar>?
        defer { if let error { seiza_string_free(error) } }
        guard let result = request.withCString({ seiza_stack_mosaic_order_json($0, &error) }) else {
            throw ImageStackError.core(CalibrationService.takeOwnedError(&error, fallback: "Could not order mosaic lights."))
        }
        defer { seiza_string_free(result) }
        let order = try JSONDecoder().decode([Int].self, from: Data(bytes: result, count: strlen(result)))
        guard order.count == urls.count, Set(order) == Set(urls.indices) else {
            throw ImageStackError.core("Seiza returned an invalid mosaic order.")
        }
        return order.map { urls[$0] }
    }

    /// Synchronous native scoring; callers run this away from the main actor.
    /// One frame at a time bounds memory use. Cancellation is checked around
    /// the call because this C ABI does not provide a cancellation callback.
    static func choose(_ urls: [URL]) throws -> StackReferenceSelection {
        guard !urls.isEmpty else { throw ImageStackError.invalidRequest("Choose reference candidates first.") }
        let accessed = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }
        let paths = urls.map(\.path)
        let json = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
        var error: UnsafeMutablePointer<CChar>?
        let pointer = json.withCString { seiza_stack_choose_reference_json($0, 1, &error) }
        guard let pointer else {
            throw ImageStackError.core(CalibrationService.takeOwnedError(
                &error, fallback: "No frame could be scored as a reference."))
        }
        defer { seiza_string_free(pointer) }
        let result = try JSONDecoder().decode(StackReferenceSelection.self,
            from: Data(bytes: pointer, count: strlen(pointer)))
        try result.validate(paths: paths)
        return result
    }
}

struct ImageStackCalibration: Equatable, Sendable {
    var bias: URL?
    var dark: URL?
    var flat: URL?
    var overridesDarkExposure = false
    var darkExposureSeconds = 300.0

    var validationMessage: String? {
        guard dark != nil || !overridesDarkExposure else {
            return "Choose a master dark before overriding its exposure."
        }
        if overridesDarkExposure,
           (!darkExposureSeconds.isFinite || darkExposureSeconds <= 0) {
            return "The master-dark exposure must be positive."
        }
        return nil
    }

    func validationMessage(for inputs: [URL]) -> String? {
        if let validationMessage { return validationMessage }
        let urls = inputs + [bias, dark, flat].compactMap { $0 }
        let paths = urls.map { $0.standardizedFileURL.path }
        guard Set(paths).count == paths.count else {
            return "Each light frame and calibration master must be a different file."
        }
        return nil
    }
}

struct ImageStackRequest: Sendable {
    let inputs: [URL]
    let output: URL
    let outputAccessURL: URL?
    let options: ImageStackOptions
    let calibration: ImageStackCalibration
    let referenceImage: URL?
    let choosesReferenceAutomatically: Bool
    let mosaicReference: URL?
    let inputsArePrestacked: Bool
    let additionalProtectedSources: [URL]
    let libraryPlan: LibraryPreparedPlan?
    /// Expanded stacks of one batch with the same key are planned on one
    /// canvas, so their outputs share dimensions and pixel positions. Nil
    /// plans this stack on its own canvas.
    let sharedCanvasKey: String?

    /// Fewest lights that can tell a sensor defect from the sky.
    static let minimumDefectLights = 3

    /// A dark already removes hot pixels, and only raw lights still have them
    /// where the sensor put them.
    private var wantsLearnedDefects: Bool {
        (options.canvasMode == .expanded ? options.learnsMosaicDefects : options.learnsFixedDefects)
            && libraryPlan == nil && calibration.dark == nil && !inputsArePrestacked
    }

    var canLearnDefects: Bool {
        wantsLearnedDefects && inputs.count >= Self.minimumDefectLights
    }

    var protectedSources: [URL] {
        inputs + additionalProtectedSources + (libraryPlan?.review.sources.map { URL(fileURLWithPath: $0.path) } ?? []) + [calibration.bias, calibration.dark, calibration.flat, referenceImage].compactMap { $0 }
    }

    init(
        inputs: [URL],
        output: URL,
        outputAccessURL: URL? = nil,
        options: ImageStackOptions,
        calibration: ImageStackCalibration,
        referenceImage: URL? = nil,
        choosesReferenceAutomatically: Bool = false,
        mosaicReference: URL? = nil,
        inputsArePrestacked: Bool = false,
        additionalProtectedSources: [URL] = [],
        libraryPlan: LibraryPreparedPlan? = nil,
        sharedCanvasKey: String? = nil
    ) {
        self.inputs = inputs
        self.output = output
        self.outputAccessURL = outputAccessURL
        self.options = options
        self.calibration = calibration
        self.referenceImage = referenceImage
        self.choosesReferenceAutomatically = choosesReferenceAutomatically
        self.mosaicReference = mosaicReference
        self.inputsArePrestacked = inputsArePrestacked
        self.additionalProtectedSources = additionalProtectedSources
        self.libraryPlan = libraryPlan
        self.sharedCanvasKey = sharedCanvasKey
    }

    func validate() throws {
        guard inputs.count >= 2 else {
            throw ImageStackError.invalidRequest("Choose at least two images to stack.")
        }
        // Mosaics learn by default, so a short one just skips it. A fixed
        // stack learns only when asked to.
        if options.canvasMode == .fixed, wantsLearnedDefects, !canLearnDefects {
            throw ImageStackError.invalidRequest("Learning sensor defects needs at least three dithered lights.")
        }
        if options.canvasMode == .expanded, referenceImage != nil {
            throw ImageStackError.invalidRequest("Expanded mosaics cannot use a shared fixed alignment image.")
        }
        if sharedCanvasKey != nil, options.canvasMode != .expanded {
            throw ImageStackError.invalidRequest("Only expanded mosaics can share a canvas.")
        }
        if sharedCanvasKey != nil, libraryPlan != nil {
            throw ImageStackError.invalidRequest("A shared mosaic canvas cannot use graded per-light calibration.")
        }
        if let message = options.validationMessage ?? calibration.validationMessage(for: inputs) {
            throw ImageStackError.invalidRequest(message)
        }
    }

    /// Opens every source and output for reading or writing. Balance each
    /// returned URL with `stopAccessingSecurityScopedResource`.
    func startAccess() -> [URL] {
        Set(protectedSources + (libraryPlan?.accessURLs ?? []) + [output, outputAccessURL].compactMap { $0 })
            .filter { $0.startAccessingSecurityScopedResource() }
    }
}

struct ImageStackGroup: Identifiable, Sendable {
    let id: String
    let filter: ImageFilenameFilter?
    let inputs: [URL]

    var fieldTitle: String? = nil
    var outputSuffix: String? = nil
    /// Outputs with the same key cover one connected patch of sky, so their
    /// expanded mosaics can share a canvas. Nil when nothing separated the
    /// lights by sky position: every output of the batch is then one mosaic.
    var canvasKey: String? = nil

    var title: String {
        if let fieldTitle { return fieldTitle + (filter.map { " · " + $0.title } ?? "") }
        return filter?.title ?? (id == "all" ? "All frames" : "Other")
    }

    var filenameSuffix: String {
        outputSuffix ?? filter?.filenameSuffix ?? "Other"
    }
}

enum ImageStackGrouping {
    /// Whether any two outputs cover the same connected patch of sky.
    static func canShareCanvas(_ groups: [ImageStackGroup]) -> Bool {
        Dictionary(grouping: groups) { $0.canvasKey ?? "" }.values.contains { $0.count > 1 }
    }

    static func hasMultipleDetectedFilters(in urls: [URL]) -> Bool {
        Set(urls.compactMap { ImageFilenameFilter.detect(in: $0)?.id }).count > 1
    }

    static func groups(for urls: [URL], splitByFilter: Bool) -> [ImageStackGroup] {
        guard splitByFilter, hasMultipleDetectedFilters(in: urls)
        else {
            return [ImageStackGroup(id: "all", filter: nil, inputs: urls)]
        }

        var order: [String] = []
        var groups: [String: ImageStackGroup] = [:]
        for url in urls {
            let filter = ImageFilenameFilter.detect(in: url)
            let key = filter?.id ?? "other"
            if groups[key] == nil {
                order.append(key)
                groups[key] = ImageStackGroup(id: key, filter: filter, inputs: [])
            }
            let current = groups[key]!
            groups[key] = ImageStackGroup(
                id: key,
                filter: current.filter,
                inputs: current.inputs + [url]
            )
        }
        return order.compactMap { groups[$0] }
    }
}

struct ImageStackJob: Sendable {
    let group: ImageStackGroup
    let request: ImageStackRequest
}

struct ImageStackBatchRequest: Sendable {
    let jobs: [ImageStackJob]
}

struct ImageStackDisposition: Decodable, Sendable {
    let source: String?
    let accepted: Bool
    let reason: String?
    var diagnostics: RegistrationDiagnostics? = nil

    struct RegistrationDiagnostics: Decodable, Sendable {
        let matchedStars: Int
        let registrationRmsPixels: Double?
    }
}

struct ImageStackProgress: Sendable {
    enum Phase: Sendable {
        case preparing
        case stacking
        case removingTransients
        case writing
    }

    let phase: Phase
    let message: String
    let completedFrames: Int
    let totalFrames: Int
    let acceptedFrames: Int
    let rejectedFrames: Int
    /// Progress through the current phase when it does not advance by
    /// input frame, as while removing transients.
    var phaseFraction: Double? = nil

    var fractionCompleted: Double? {
        if let phaseFraction {
            return min(max(phaseFraction, 0), 1)
        }
        guard totalFrames > 0 else { return nil }
        return min(max(Double(completedFrames) / Double(totalFrames), 0), 1)
    }
}

struct ImageStackResult: Sendable {
    let output: URL
    let acceptedFrames: Int
    let rejectedFrames: Int
    let dispositions: [ImageStackDisposition]
    var snrAnalysis: StackSnrAnalysis = .empty
    var snrWarning: String? = nil
    /// Set when transient removal was requested but did not run, saying
    /// why; the stack was written from the live result instead.
    var transientNote: String? = nil
    var referenceNote: String? = nil
    var matchedMosaicBackgrounds = false
    var mosaicDiagnostics: MosaicStackDiagnostics? = nil
    /// Something about the mosaic the person should see without opening the
    /// details: a replaced anchor, or a large share of lights left out.
    var mosaicWarning: String? = nil
}

struct ImageStackBatchResult: Sendable {
    let results: [ImageStackResult]
    let outputAccessURLs: [URL]

    var acceptedFrames: Int { results.reduce(0) { $0 + $1.acceptedFrames } }
    var rejectedFrames: Int { results.reduce(0) { $0 + $1.rejectedFrames } }
}

private struct ImageStackBatchCancellation: Error {
    let completedOutputs: [URL]
}

private struct ImageStackBatchFailure: LocalizedError {
    let underlying: Error
    let completedOutputs: [URL]

    var errorDescription: String? {
        let saved = completedOutputs.map(\.lastPathComponent).joined(separator: ", ")
        return "\(underlying.localizedDescription) Already saved: \(saved)."
    }
}

enum ImageStackError: LocalizedError {
    case invalidRequest(String)
    case core(String)
    case noAdditionalFrames([ImageStackDisposition])

    var errorDescription: String? {
        switch self {
        case .invalidRequest(let message), .core(let message):
            return message
        case .noAdditionalFrames(let dispositions):
            let reason = dispositions.compactMap(\.reason).first
            if let reason {
                return "No frame beyond the reference was accepted. \(reason)"
            } else {
                return "No frame beyond the reference was accepted."
            }
        }
    }
}

final class ImageStackCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    /// Stops long native calls, such as transient removal, mid-call. Nil
    /// only if the core could not create a signal; cancellation then waits
    /// for the call to return.
    let nativeSignal: CalibrationCancelSignal?

    init() {
        nativeSignal = try? CalibrationCancelSignal()
    }

    var isCancelled: Bool {
        lock.withLock { value }
    }

    func cancel() {
        lock.withLock { value = true }
        nativeSignal?.cancel()
    }
}

enum ImageStackEngine {
    static func stack(
        request: ImageStackRequest,
        cancellation: ImageStackCancellation,
        progress: @Sendable (ImageStackProgress) -> Void,
        opening: MosaicOpening? = nil,
        sharedCanvas: SharedMosaicCanvas? = nil,
        separateReason: String? = nil
    ) throws -> ImageStackResult {
        // Taking the plan below leaves nothing to close.
        defer { opening?.plan.close() }
        try request.validate()

        let accessedURLs = request.startAccess()
        defer { accessedURLs.forEach { $0.stopAccessingSecurityScopedResource() } }
        try StackInputProtection.validate(output: request.output, sources: request.protectedSources)

        if cancellation.isCancelled { throw CancellationError() }
        progress(ImageStackProgress(
            phase: .preparing,
            message: "Opening reference image…",
            completedFrames: 0,
            totalFrames: request.inputs.count,
            acceptedFrames: 0,
            rejectedFrames: 0
        ))

        if let plan = request.libraryPlan { try CalibrationLibraryService.verify(plan.review.sources) }
        var errorPointer: UnsafeMutablePointer<CChar>?
        let expanded = request.options.canvasMode == .expanded
        var orderedInputs = request.inputs
        var candidates = [orderedInputs[0]]
        // An expanded mosaic orders and scores its lights as it is planned.
        if !expanded, request.choosesReferenceAutomatically {
            progress(ImageStackProgress(phase: .preparing,
                message: "Scoring \(request.inputs.count) channel reference candidates…",
                completedFrames: 0, totalFrames: request.inputs.count, acceptedFrames: 0, rejectedFrames: 0))
            let ranked = try StackReferenceSelector.choose(orderedInputs)
            if cancellation.isCancelled { throw CancellationError() }
            candidates = ranked.candidateIndices.map { orderedInputs[$0] }
        }
        if !expanded { progress(ImageStackProgress(phase: .preparing,
            message: request.referenceImage == nil ? "Opening channel reference…"
                : "Aligning channel reference to shared image (up to \(candidates.count) candidates)…",
            completedFrames: 0, totalFrames: request.inputs.count, acceptedFrames: 0, rejectedFrames: 0)) }
        var canvasNote: String?
        var defectNote: String?
        var planned: MosaicOpening?
        let opened: (handle: OpaquePointer, selection: StackChannelReferenceSelection?)
        if expanded {
            let mosaic = try opening ?? MosaicAnchor.openOwnCanvas(request, cancellation: cancellation) { message in
                progress(ImageStackProgress(phase: .preparing, message: message, completedFrames: 0,
                    totalFrames: request.inputs.count, acceptedFrames: 0, rejectedFrames: 0))
            }
            planned = mosaic
            orderedInputs = mosaic.inputs
            candidates = [orderedInputs[0]]
            opened = (try mosaic.plan.take(), nil)
            canvasNote = MosaicAnchor.join(mosaic.plan.note,
                "Mosaic reference: \(orderedInputs[0].lastPathComponent).", mosaic.options.defectNote)
        } else if let plan = request.libraryPlan {
            // Each ranked candidate must open with its own complete calibration
            // gate. A failed open owns no state and cannot leak the previous set.
            var selected: (handle: OpaquePointer, selection: StackChannelReferenceSelection?)?
            var failures: [String] = []
            for candidate in candidates {
                let session = try plan.session(for: candidate.path)
                var options = try JSONSerialization.jsonObject(with: request.options.jsonData) as! [String: Any]
                // This existing StackOptions subdocument uses native snake_case;
                // file-coordinator reports use the C ABI's camelCase fields.
                let fields = ["allow_flat_gain_offset_mismatch", "exposure_seconds", "exposure_fraction", "dark_temperature_c", "rotation_deg", "focal_length_mm", "light_rotation"]
                let values = Dictionary(uniqueKeysWithValues: fields.compactMap { key -> (String, LibraryJSON)? in
                    let value = session.tolerances[key]
                    if case .null = value { return nil }
                    return (key, value)
                })
                let gate = try JSONSerialization.jsonObject(with: JSONEncoder().encode(values)) as! [String: Any]
                // StackOptions accepts application gates only; master cohort
                // temperature/session windows belong to file-session policy.
                options["match_tolerances"] = gate
                let json = String(decoding: try JSONSerialization.data(withJSONObject: options), as: UTF8.self)
                do {
                    selected = try StackNativeOpener.open(candidates: [candidate.path],
                        referenceImagePath: request.referenceImage?.path, optionsJSON: json,
                        calibration: session.calibration)
                    candidates = [candidate]
                    break
                } catch { failures.append("\(candidate.lastPathComponent): \(error.localizedDescription)") }
            }
            guard let selected else { throw ImageStackError.core(failures.joined(separator: "\n")) }
            opened = selected
        } else {
            let prepared = try MosaicAnchor.prepareOptions(request, inputs: request.inputs,
                cancellation: cancellation) { message in
                progress(ImageStackProgress(phase: .preparing, message: message, completedFrames: 0,
                    totalFrames: request.inputs.count, acceptedFrames: 0, rejectedFrames: 0))
            }
            defectNote = prepared.defectNote
            opened = try StackNativeOpener.open(candidates: candidates.map(\.path),
                referenceImagePath: request.referenceImage?.path, optionsJSON: prepared.json,
                calibration: request.calibration)
        }
        var liveStacker: OpaquePointer? = opened.handle
        defer {
            if let liveStacker {
                seiza_live_stacker_free(liveStacker)
            }
        }

        if cancellation.isCancelled { throw CancellationError() }
        let mosaicScratch = request.options.matchesMosaicBackgrounds
            ? request.output.deletingLastPathComponent().path : nil
        if let mosaicScratch {
            try LiveStackReintegration.retainFrames(opened.handle, directory: mosaicScratch)
        }
        let chosen = URL(fileURLWithPath: opened.selection?.channelReferencePath ?? candidates[0].path)
        if !expanded { orderedInputs = [chosen] + request.inputs.filter { $0.path != chosen.path } }
        let initialCount = !expanded && request.referenceImage == nil ? 1 : 0
        let referenceNote = canvasNote ?? MosaicAnchor.join(opened.selection.map { selection in
            "Alignment image: \(request.referenceImage!.lastPathComponent). " + selection.summary
        }, defectNote)
        var dispositions: [ImageStackDisposition] = []
        var unreadableFrames = 0
        let snrDepths = expanded ? nil : StackSnrMeasurementSchedule.depths(
            totalFrames: request.inputs.count)
        var snrAttemptedDepths: Set<Int> = []
        var snrSamples: [StackSnrMeasurement] = []
        var snrWarning: String?
        tryMeasureSnr(
            liveStacker,
            scheduledDepths: snrDepths,
            attemptedDepths: &snrAttemptedDepths,
            samples: &snrSamples,
            warning: &snrWarning,
            includeCurrentDepth: false)
        progress(ImageStackProgress(
            phase: .stacking,
            message: referenceNote ?? chosen.lastPathComponent,
            completedFrames: initialCount,
            totalFrames: request.inputs.count,
            acceptedFrames: initialCount,
            rejectedFrames: 0
        ))

        for (offset, url) in orderedInputs.dropFirst(initialCount).enumerated() {
            if cancellation.isCancelled { throw CancellationError() }
            if let plan = request.libraryPlan {
                try plan.verifyActiveSources(for: url.path)
                if !expanded, let liveStacker { try plan.session(for: url.path).apply(to: liveStacker) }
            }
            errorPointer = nil
            let responsePointer = url.path.withCString { path in
                seiza_live_stacker_push_fits_json(liveStacker, path, &errorPointer)
            }
            if let responsePointer {
                defer { seiza_string_free(responsePointer) }
                let data = Data(bytes: responsePointer, count: strlen(responsePointer))
                dispositions.append(try JSONDecoder().decode(
                    ImageStackDisposition.self,
                    from: data
                ))
            } else {
                unreadableFrames += 1
                dispositions.append(ImageStackDisposition(
                    source: url.path,
                    accepted: false,
                    reason: CalibrationService.takeOwnedError(
                        &errorPointer,
                        fallback: "Seiza returned an invalid stacking response.")
                ))
            }

            let accepted = Int(seiza_live_stacker_accepted_frames(liveStacker))
            let rejected = Int(seiza_live_stacker_rejected_frames(liveStacker))
                + unreadableFrames
            if initialCount == 0, offset == 0, accepted != 1 {
                throw ImageStackError.core(dispositions.last?.reason
                    ?? "The selected channel reference could not be integrated.")
            }
            tryMeasureSnr(
                liveStacker,
                scheduledDepths: snrDepths,
                attemptedDepths: &snrAttemptedDepths,
                samples: &snrSamples,
                warning: &snrWarning,
                includeCurrentDepth: false)
            progress(ImageStackProgress(
                phase: .stacking,
                message: url.lastPathComponent,
                completedFrames: offset + initialCount + 1,
                totalFrames: request.inputs.count,
                acceptedFrames: accepted,
                rejectedFrames: rejected
            ))
        }

        if cancellation.isCancelled { throw CancellationError() }
        if let plan = request.libraryPlan { try CalibrationLibraryService.verify(plan.review.sources) }
        guard seiza_live_stacker_accepted_frames(liveStacker) > 1 else {
            throw ImageStackError.noAdditionalFrames(dispositions)
        }
        // The next filter borrows this stack's grid, which finishing releases.
        if let sharedCanvas, let handle = liveStacker, let planned {
            let accepted = Int(seiza_live_stacker_accepted_frames(handle))
            let rejected = Int(seiza_live_stacker_rejected_frames(handle)) + unreadableFrames
            try sharedCanvas.handOff(from: MosaicCanvasSource(handle: handle,
                nativeNoteCount: planned.plan.nativeNoteCount)) { message in
                progress(ImageStackProgress(phase: .preparing, message: message,
                    completedFrames: request.inputs.count, totalFrames: request.inputs.count,
                    acceptedFrames: accepted, rejectedFrames: rejected))
            }
            if cancellation.isCancelled { throw CancellationError() }
        }
        tryMeasureSnr(
            liveStacker,
            scheduledDepths: snrDepths,
            attemptedDepths: &snrAttemptedDepths,
            samples: &snrSamples,
            warning: &snrWarning,
            includeCurrentDepth: true)
        let acceptedBeforeFinish = Int(seiza_live_stacker_accepted_frames(liveStacker))
        let rejectedBeforeFinish = Int(seiza_live_stacker_rejected_frames(liveStacker))
            + unreadableFrames

        var reintegrated: LiveStackFinishedSnapshot?
        defer { reintegrated?.free() }
        var transientNote: String?
        if request.options.removesTransients, let handle = liveStacker {
            do {
                if let reason = try LiveStackReintegration.unavailableReason(handle) {
                    if mosaicScratch != nil { throw ImageStackError.core("Cannot match mosaic backgrounds. " + reason) }
                    transientNote = "Transients were not removed: \(reason)"
                } else {
                    progress(ImageStackProgress(
                        phase: .removingTransients,
                        message: mosaicScratch == nil ? "Removing transients…" : "Matching panel backgrounds…",
                        completedFrames: request.inputs.count,
                        totalFrames: request.inputs.count,
                        acceptedFrames: acceptedBeforeFinish,
                        rejectedFrames: rejectedBeforeFinish,
                        phaseFraction: 0
                    ))
                    let sigmas = request.options.reintegrationSigmas
                    func report(_ step: LiveStackReintegrationProgress) {
                        let message: String
                        if mosaicScratch == nil {
                            message = step.message
                        } else if step.pass == 0 {
                            message = "Matching panel backgrounds…"
                        } else {
                            message = "Integrating matched mosaic (\(step.index + 1)/\(step.count))"
                        }
                        progress(ImageStackProgress(
                            phase: .removingTransients,
                            message: message,
                            completedFrames: request.inputs.count,
                            totalFrames: request.inputs.count,
                            acceptedFrames: acceptedBeforeFinish,
                            rejectedFrames: rejectedBeforeFinish,
                            phaseFraction: step.fractionCompleted
                        ))
                    }
                    if let mosaicScratch {
                        reintegrated = try LiveStackReintegration.finish(&liveStacker,
                            directory: mosaicScratch, lowSigma: sigmas.low, highSigma: sigmas.high,
                            cancel: cancellation.nativeSignal, progress: report)
                    } else {
                        reintegrated = try LiveStackReintegration.run(handle,
                            lowSigma: sigmas.low, highSigma: sigmas.high,
                            cancel: cancellation.nativeSignal, progress: report)
                    }
                }
            } catch {
                if cancellation.isCancelled { throw CancellationError() }
                if mosaicScratch != nil { throw error }
                transientNote = "Transients were not removed: "
                    + error.localizedDescription
            }
        }

        if cancellation.isCancelled { throw CancellationError() }
        progress(ImageStackProgress(
            phase: .writing,
            message: "Writing \(request.output.lastPathComponent)…",
            completedFrames: request.inputs.count,
            totalFrames: request.inputs.count,
            acceptedFrames: acceptedBeforeFinish,
            rejectedFrames: rejectedBeforeFinish
        ))

        let coverage: MosaicCoverage?
        do {
            if let reintegrated {
                coverage = expanded ? try reintegrated.readCoverage(cancellation: cancellation) : nil
                if cancellation.isCancelled { throw CancellationError() }
                try reintegrated.writeFITS(to: request.output.path)
            } else {
                errorPointer = nil
                guard let snapshot = seiza_live_stacker_finish(&liveStacker, &errorPointer) else {
                    throw ImageStackError.core(CalibrationService.takeOwnedError(
                        &errorPointer, fallback: "Seiza returned an invalid stacking response."))
                }
                defer { seiza_stack_snapshot_free(snapshot) }
                coverage = expanded ? try MosaicCoverage.read(snapshot, cancellation: cancellation) : nil
                if cancellation.isCancelled { throw CancellationError() }
                try LiveStackAtomicFITS.write(to: request.output.path) {
                    stagingPath, stagingError in
                    stagingPath.withCString { path in
                        seiza_stack_snapshot_write_fits(snapshot, path, &stagingError)
                    }
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ImageStackError.core(error.localizedDescription)
        }
        let rejected = reintegrated.map { $0.rejectedFrames + unreadableFrames } ?? rejectedBeforeFinish
        let rejectionWarning = expanded ? MosaicAnchor.rejectionWarning(dispositions, rejected: rejected,
            total: request.inputs.count, pinnedReference: MosaicAnchor.isPinned(request)) : nil
        return ImageStackResult(
            output: request.output,
            acceptedFrames: reintegrated?.acceptedFrames ?? acceptedBeforeFinish,
            rejectedFrames: rejected,
            dispositions: dispositions,
            snrAnalysis: StackSnrAnalyzer.analyze(snrSamples),
            snrWarning: snrWarning,
            transientNote: transientNote,
            referenceNote: referenceNote.map {
                mosaicScratch == nil ? $0 : $0 + " Final integration ran with overlap matching enabled."
            },
            matchedMosaicBackgrounds: mosaicScratch != nil,
            mosaicDiagnostics: expanded ? MosaicStackDiagnostics(coverage: coverage, dispositions: dispositions,
                                                                  sensorRegions: planned?.plan.sensorRegions) : nil,
            mosaicWarning: MosaicAnchor.join(separateReason, planned?.anchorNote, rejectionWarning)
        )
    }

    /// Measures accumulator noise at the scheduled doubling depths and once
    /// more at the final depth. A missing reading or a failure never affects
    /// the stack; the first failure is kept as a warning.
    private static func tryMeasureSnr(
        _ liveStacker: OpaquePointer?,
        scheduledDepths: Set<Int>?,
        attemptedDepths: inout Set<Int>,
        samples: inout [StackSnrMeasurement],
        warning: inout String?,
        includeCurrentDepth: Bool
    ) {
        guard let liveStacker, let scheduledDepths else { return }
        let accepted = Int(seiza_live_stacker_accepted_frames(liveStacker))
        guard accepted > 0 else { return }
        if includeCurrentDepth {
            // The closing measurement may retry a depth that was unavailable
            // earlier.
        } else {
            guard scheduledDepths.contains(accepted),
                attemptedDepths.insert(accepted).inserted
            else { return }
        }
        guard !samples.contains(where: { Int($0.frames) == accepted }) else { return }

        var nativeSample = SeizaSnrSample()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let result = seiza_live_stacker_measure_depth(
            liveStacker, &nativeSample, &errorPointer)
        switch result {
        case 1:
            CalibrationService.discardError(&errorPointer)
            let sample = StackSnrSample(native: nativeSample)
            guard Int(sample.frames) == accepted else { return }
            samples.append(StackSnrMeasurement(
                frames: sample.frames,
                noise: sample.noise,
                background: sample.background,
                signal: sample.signal))
        case 0 where errorPointer == nil:
            break
        default:
            let message = CalibrationService.takeOwnedError(
                &errorPointer, fallback: "The Seiza core could not measure the stack.")
            if warning == nil {
                warning = "SNR analysis was unavailable: \(message)"
            }
        }
    }

}

enum ImageStackBatchEngine {
    static func stack(
        request: ImageStackBatchRequest,
        cancellation: ImageStackCancellation,
        progress: @Sendable (ImageStackProgress) -> Void
    ) throws -> ImageStackBatchResult {
        guard !request.jobs.isEmpty else {
            throw ImageStackError.invalidRequest("Choose at least one stack group.")
        }
        let sources = request.jobs.flatMap { $0.request.protectedSources }
        var outputs: [URL] = []
        for job in request.jobs {
            try StackInputProtection.validate(output: job.request.output, sources: sources + outputs)
            outputs.append(job.request.output)
        }
        let canvases = SharedMosaicCanvas.group(request.jobs, cancellation: cancellation)
        defer { canvases.values.forEach { $0.close() } }
        // Planning a shared canvas reads the lights of all its filters.
        var accessedURLs: [URL] = []
        defer { accessedURLs.forEach { $0.stopAccessingSecurityScopedResource() } }
        for index in canvases.keys.sorted() {
            try request.jobs[index].request.validate()
            accessedURLs += request.jobs[index].request.startAccess()
        }
        let totalFrames = request.jobs.reduce(0) { $0 + $1.request.inputs.count }
        var completedFrames = 0
        var acceptedFrames = 0
        var rejectedFrames = 0
        var results: [Int: ImageStackResult] = [:]
        var completedOutputs: [URL] = []
        var pending = Array(request.jobs.indices)
        var active: SharedMosaicCanvas?

        while let first = pending.first {
            // A started canvas runs to its last filter before anything else,
            // so its handed-over stack is not held across other work.
            var index = first
            let completedBeforeJob = completedFrames
            let acceptedBeforeJob = acceptedFrames
            let rejectedBeforeJob = rejectedFrames
            let result: ImageStackResult
            do {
                if cancellation.isCancelled { throw CancellationError() }
                var canvas = active?.nextJob == nil ? canvases[index] : active
                var opening: MosaicOpening?
                var separateReason: String?
                if let shared = canvas {
                    if !shared.isPlanned {
                        try shared.plan { message in
                            progress(ImageStackProgress(phase: .preparing, message: "Shared canvas: " + message,
                                completedFrames: completedBeforeJob, totalFrames: totalFrames,
                                acceptedFrames: acceptedBeforeJob, rejectedFrames: rejectedBeforeJob))
                        }
                    }
                    if let next = shared.nextJob {
                        active = shared
                        // The filter whose light anchors the canvas runs first.
                        index = next
                        opening = try shared.take()
                    } else {
                        // Every filter still waiting could not join the others.
                        separateReason = shared.separateReason(index)
                        canvas = nil
                    }
                }
                let job = request.jobs[index]
                let prefix = request.jobs.count > 1 ? "\(job.group.title): " : ""
                result = try ImageStackEngine.stack(
                    request: job.request,
                    cancellation: cancellation,
                    progress: { update in
                        progress(ImageStackProgress(
                            phase: update.phase,
                            message: prefix + update.message,
                            completedFrames: completedBeforeJob + update.completedFrames,
                            totalFrames: totalFrames,
                            acceptedFrames: acceptedBeforeJob + update.acceptedFrames,
                            rejectedFrames: rejectedBeforeJob + update.rejectedFrames,
                            phaseFraction: update.phaseFraction
                        ))
                    },
                    opening: opening, sharedCanvas: canvas, separateReason: separateReason
                )
            } catch is CancellationError {
                throw ImageStackBatchCancellation(completedOutputs: completedOutputs)
            } catch {
                guard !completedOutputs.isEmpty else { throw error }
                throw ImageStackBatchFailure(underlying: error, completedOutputs: completedOutputs)
            }
            pending.removeAll { $0 == index }
            results[index] = result
            completedOutputs.append(result.output)
            completedFrames += request.jobs[index].request.inputs.count
            acceptedFrames += result.acceptedFrames
            rejectedFrames += result.rejectedFrames
        }
        let outputAccessURLs = Array(Set(
            request.jobs.compactMap { $0.request.outputAccessURL }
        ))
        return ImageStackBatchResult(
            results: request.jobs.indices.compactMap { index in
                guard var result = results[index] else { return nil }
                if let shared = canvases[index]?.sharedNote(index) {
                    result.referenceNote = MosaicAnchor.join(result.referenceNote, shared)
                }
                return result
            },
            outputAccessURLs: outputAccessURLs
        )
    }
}

@MainActor
final class ImageStackCoordinator: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var isCancelling = false
    @Published private(set) var progress: ImageStackProgress?
    @Published private(set) var errorMessage: String?
    @Published private(set) var cancellationMessage: String?

    private var cancellation: ImageStackCancellation?
    private var task: Task<Void, Never>?

    func start(
        request: ImageStackBatchRequest,
        onSuccess: @escaping @MainActor (ImageStackBatchResult) -> Void
    ) {
        guard !isRunning else { return }
        let cancellation = ImageStackCancellation()
        self.cancellation = cancellation
        isRunning = true
        isCancelling = false
        errorMessage = nil
        cancellationMessage = nil
        progress = ImageStackProgress(
            phase: .preparing,
            message: "Preparing stack…",
            completedFrames: 0,
            totalFrames: request.jobs.reduce(0) { $0 + $1.request.inputs.count },
            acceptedFrames: 0,
            rejectedFrames: 0
        )

        task = Task { [weak self] in
            ImageRenderQueue.suspendThumbnailWork()
            defer { ImageRenderQueue.resumeThumbnailWork() }
            let (updates, continuation) = AsyncStream.makeStream(of: ImageStackProgress.self)
            let progressTask = Task { @MainActor [weak self] in
                for await update in updates {
                    self?.progress = update
                }
            }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try ImageStackBatchEngine.stack(
                        request: request,
                        cancellation: cancellation,
                        progress: { continuation.yield($0) }
                    )
                }.value
                continuation.finish()
                await progressTask.value
                guard let self else { return }
                self.isRunning = false
                self.cancellation = nil
                self.task = nil
                onSuccess(result)
            } catch let cancellation as ImageStackBatchCancellation {
                continuation.finish()
                await progressTask.value
                guard let self else { return }
                self.isRunning = false
                self.isCancelling = false
                self.cancellation = nil
                self.task = nil
                if cancellation.completedOutputs.isEmpty {
                    self.cancellationMessage = "Stacking was canceled. No output was written."
                } else {
                    let saved = cancellation.completedOutputs
                        .map(\.lastPathComponent)
                        .joined(separator: ", ")
                    self.cancellationMessage = "Stacking was canceled. Already saved: \(saved)."
                }
            } catch {
                continuation.finish()
                await progressTask.value
                guard let self else { return }
                self.isRunning = false
                self.isCancelling = false
                self.cancellation = nil
                self.task = nil
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func cancel() {
        guard isRunning, !isCancelling else { return }
        isCancelling = true
        cancellation?.cancel()
    }
}

/// Processing failures stay visible even when configuration also needs attention.
struct StackSetupStatus {
    let message: String
    let symbol: String
    let isFailure: Bool
    init?(error: String?, validation: String?, notice: String?) {
        if let error {
            message = "Stacking failed: " + error
            symbol = "exclamationmark.triangle.fill"
            isFailure = true
        } else if let validation {
            message = validation
            symbol = "exclamationmark.circle"
            isFailure = false
        } else if let notice {
            message = notice
            symbol = "info.circle"
            isFailure = false
        } else { return nil }
    }
}

enum StackSetupTab: Hashable { case inputs, calibration, processing, review }

struct FolderPathControl: NSViewRepresentable {
    let url: URL?
    let label: String
    func makeNSView(context: Context) -> NSPathControl {
        let view = NSPathControl()
        view.pathStyle = .popUp
        view.placeholderString = "No folder selected"
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
    func updateNSView(_ view: NSPathControl, context: Context) {
        view.url = url
        view.setAccessibilityLabel(label)
        view.toolTip = url?.path
    }
}

/// Asks an open Stack Images window to switch to Expanded Mosaic.
@MainActor final class StackMosaicRequest: ObservableObject {
    @Published private(set) var number = 0
    func send() { number += 1 }
}

@MainActor final class ImageStackWindowController: NSObject, NSWindowDelegate {
    private static var windows: [UUID: ImageStackWindowController] = [:]
    static let standaloneID = UUID()

    static func reactivateFocused() -> Bool {
        guard let key = NSApp.keyWindow, let existing = windows.values.first(where: { $0.window === key }) else {
            return false
        }
        existing.window.makeKeyAndOrderFront(nil)
        return true
    }

    private let id: UUID
    private var window: NSWindow!
    private var busy = false
    private var accessed: [URL] = []
    private let mosaicRequest = StackMosaicRequest()

    /// An open window keeps its mode, unless a mosaic is asked for while it is idle.
    static func present(id: UUID, urls: [URL], sourceAccessURLs: [URL], canvasMode: StackCanvasMode = .fixed, onComplete: @escaping (ImageStackBatchResult) -> Void) {
        if let existing = windows[id] {
            if canvasMode == .expanded, !existing.busy { existing.mosaicRequest.send() }
            existing.window.makeKeyAndOrderFront(nil)
            return
        }
        let controller = ImageStackWindowController(id: id, urls: urls, sourceAccessURLs: sourceAccessURLs, canvasMode: canvasMode, onComplete: onComplete)
        windows[id] = controller
        controller.window.makeKeyAndOrderFront(nil)
    }
    private init(id: UUID, urls: [URL], sourceAccessURLs: [URL], canvasMode: StackCanvasMode, onComplete: @escaping (ImageStackBatchResult) -> Void) {
        self.id = id
        super.init()
        accessed = (sourceAccessURLs + urls).filter { $0.startAccessingSecurityScopedResource() }
        let root = ImageStackWorkflowView(urls: urls, sourceAccessURLs: sourceAccessURLs,
            canvasMode: canvasMode, mosaicRequest: mosaicRequest,
            onClose: { [weak self] in self?.window.close() },
            onBusyChange: { [weak self] busy in
                self?.busy = busy
                self?.window.standardWindowButton(.closeButton)?.isEnabled = !busy
            }, onComplete: onComplete)
        window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.title = "Stack Images"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 940, height: 780))
        window.minSize = NSSize(width: 800, height: 640)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { !busy }
    func windowWillClose(_ notification: Notification) {
        accessed.forEach { $0.stopAccessingSecurityScopedResource() }
        accessed.removeAll()
        Self.windows[id] = nil
    }
}

struct ImageStackWorkflowView: View {
    let urls: [URL]
    let sourceAccessURLs: [URL]
    @ObservedObject private var mosaicRequest: StackMosaicRequest
    @StateObject private var frameImporter = StackFrameImporter()
    @State private var importedFrames: StackInputSelection?
    @State private var showsImportNotes = false
    @State private var importNotice: String?
    @State private var importTask: Task<Void, Never>?
    @State private var importedSources: [URL] = []
    private var allAccessURLs: [URL] { sourceAccessURLs + frameImporter.accessURLs }
    private var protectedSources: [URL] { urls + importedSources + allAccessURLs + providedCalibration }
    private var lightURLs: [URL] { importedFrames?.lights ?? [] }
    private var usesPrestackedPanels: Bool { importedFrames?.kind == .panels }
    private var canLearnSensorDefects: Bool {
        !usesPrestackedPanels && calibrationSource != .automatic && calibration.dark == nil
    }
    private var usesDefaultMosaicReference: Bool { options.canvasMode == .expanded }
    let onComplete: (ImageStackBatchResult) -> Void

    let onClose: () -> Void
    let onBusyChange: (Bool) -> Void
    @State private var setupTab = StackSetupTab.inputs
    @StateObject private var coordinator = ImageStackCoordinator()
    @StateObject private var libraryModel = CalibrationLibraryModel()
    @State private var selectedURLs: Set<URL>
    @State private var reviewFilter = ""
    @State private var reviewingQuality = false
    @State private var referenceURLs: [String: URL] = [:]
    @State private var automaticReferenceGroups: Set<String> = []
    @State private var referenceImage: URL?
    @State private var options = ImageStackOptions()
    @State private var sharesMosaicCanvas = true
    @State private var matchesMosaicBackgrounds = true
    @State private var correctsMosaicGradient = true
    @State private var lastManualCanvasLimit = 256
    @State private var calibration = ImageStackCalibration()
    @State private var calibrationSource = StackCalibrationSource.masters
    @State private var calibrationLibrary: URL?
    @State private var providedCalibration: [URL] = []
    @State private var splitByFilenameFilter = true
    @State private var outputBaseName = "stacked"
    @State private var groupsPanelsAutomatically = false
    @State private var panelAnalysis: SkyPanelAnalysis?
    @State private var overlapWasEdited = false
    @State private var showsAdvancedOptions = false
    @State private var isChoosingFile = false
    @State private var isPreparingCalibration = false
    @State private var preparationMessage = ""
    @State private var preparationNotice: String?
    @State private var pendingWarnings: [String]?
    @State private var pendingFlatReviews: [FlatQualityReview] = []
    @State private var pendingJobs: [ImageStackJob]?
    @State private var preparationTask: Task<Void, Never>?

    init(urls: [URL], sourceAccessURLs: [URL] = [], canvasMode: StackCanvasMode = .fixed, mosaicRequest: StackMosaicRequest, onClose: @escaping () -> Void = {}, onBusyChange: @escaping (Bool) -> Void = { _ in }, onComplete: @escaping (ImageStackBatchResult) -> Void) {
        self.urls = urls
        self.sourceAccessURLs = sourceAccessURLs
        self.onComplete = onComplete
        self.onClose = onClose
        self.onBusyChange = onBusyChange
        self.mosaicRequest = mosaicRequest
        var options = ImageStackOptions()
        options.selectCanvasMode(canvasMode, keepingOverlap: false)
        _options = State(initialValue: options)
        _selectedURLs = State(initialValue: [])
        _importedFrames = State(initialValue: urls.isEmpty ? StackInputSelection() : nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            if importedFrames == nil {
                VStack(spacing: 16) {
                    ProgressView("Reading frame types…")
                    Text("Separating lights and calibration frames using FITS/XISF headers.").foregroundStyle(.secondary)
                    Button("Cancel") { onClose() }.keyboardShortcut(.cancelAction)
                }
            } else if coordinator.isRunning || isPreparingCalibration {
                progressView
            } else {
                configurationView
            }
        }
        .frame(minWidth: 780, idealWidth: 920, minHeight: 600, idealHeight: 760)
        .interactiveDismissDisabled(coordinator.isRunning || isPreparingCalibration)
        .task { await importFrames() }
        .onChange(of: mosaicRequest.number) { _, _ in
            options.selectCanvasMode(.expanded, keepingOverlap: overlapWasEdited)
        }
        .sheet(isPresented: $reviewingQuality) {
            LightQualitySheet(urls: selectedFrames, fallback: reviewFilter,
                              panels: groupsPanelsAutomatically ? panelAnalysis : nil) { exclusions in
                selectedURLs.subtract(exclusions)
            }
        }
        .sheet(isPresented: warningSheetBinding) {
            CalibrationWarningsSheet(
                warnings: pendingWarnings ?? [],
                reviews: pendingFlatReviews,
                primaryTitle: "Continue Stacking",
                onPrimary: {
                    let jobs = pendingJobs
                    pendingWarnings = nil
                    pendingFlatReviews = []
                    pendingJobs = nil
                    if let jobs {
                        startBatch(jobs)
                    }
                },
                onCancel: {
                    pendingWarnings = nil
                    pendingFlatReviews = []
                    pendingJobs = nil
                    preparationNotice = "Stacking was cancelled before any light "
                        + "frames were processed."
                })
        }
        .onChange(of: coordinator.isRunning || isPreparingCalibration || isChoosingFile) { _, busy in onBusyChange(busy) }
        .onChange(of: libraryLights) { _, _ in analyzeCalibration() }
        .onChange(of: calibrationLibrary) { _, _ in analyzeCalibration() }
        .onChange(of: providedCalibration) { _, _ in analyzeCalibration() }
        .onChange(of: libraryModel.preferences.reviewInputs) { _, _ in analyzeCalibration() }
        .onChange(of: calibrationSource) { _, _ in analyzeCalibration() }
        .onDisappear {
            importTask?.cancel()
            libraryModel.task?.cancel()
            preparationTask?.cancel()
        }
    }

    private func panelSelection(_ analysis: SkyPanelAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Select panels to include").font(.headline)
            ForEach(Array(analysis.fields.enumerated()), id: \.element.id) { index, field in
                Text("Sky field \(index + 1)").font(.subheadline.weight(.semibold))
                ForEach(field.panels) { panel in
                    HStack(alignment: .top, spacing: 8) {
                        Toggle("Include \(panel.title)", isOn: Binding(
                            get: { panel.frames.allSatisfy { selectedURLs.contains($0.url) } },
                            set: { checked in
                                for frame in panel.frames {
                                    if checked { selectedURLs.insert(frame.url) }
                                    else { selectedURLs.remove(frame.url) }
                                }
                            }))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .accessibilityLabel("Include \(panel.title)")
                        DisclosureGroup {
                            ForEach(panel.frames, id: \.url) { frame in
                                Toggle(frame.url.lastPathComponent, isOn: selectedBinding(for: frame.url))
                                    .toggleStyle(.checkbox)
                                    .help(frame.url.path)
                            }
                        } label: {
                            Text("\(panel.title) · \(panel.frames.count) exposures · \(panel.position)")
                                .font(.caption)
                        }
                    }
                }
            }
            if !analysis.failures.isEmpty {
                DisclosureGroup("Excluded (\(analysis.failures.count))") {
                    ForEach(analysis.failures) { failure in
                        Text("\(failure.url.lastPathComponent): \(failure.reason)")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func analyzePanels() {
        let inputs = selectedFrames
        let catalog = CatalogAccess.resolve()
        isPreparingCalibration = true
        preparationMessage = "Solving selected lights…"
        preparationNotice = nil
        preparationTask = Task { @MainActor in
            let worker = Task.detached(priority: .userInitiated) {
                try SkyPanelService.analyze(inputs, catalog: catalog) { message in
                    Task { @MainActor in preparationMessage = message }
                }
            }
            do {
                let analysis = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                // Commit analysis and selection together; cancellation leaves the prior analysis intact.
                panelAnalysis = analysis
                selectedURLs = Set(analysis.fields.first?.panels.flatMap(\.frames).map(\.url) ?? [])
                preparationNotice = "Found \(analysis.fields.count) sky fields; \(analysis.failures.count) excluded. Review the selected panels before stacking."
            } catch is CancellationError { preparationNotice = "Panel analysis was cancelled." }
            catch { preparationNotice = error.localizedDescription }
            isPreparingCalibration = false
        }
    }

    private var warningSheetBinding: Binding<Bool> {
        Binding(
            get: { pendingWarnings != nil },
            set: { presented in
                if !presented, pendingWarnings != nil {
                    pendingWarnings = nil
                    pendingFlatReviews = []
                    pendingJobs = nil
                }
            })
    }

    private var configurationView: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Stack Images")
                        .font(.title2.weight(.semibold))
                }
                Spacer()
            }
            .padding(20)

            Divider()

            TabView(selection: $setupTab) {
                Form {
                    Section("Summary") {
                        StackAddFramesMenu(action: addFrames)
                            .disabled(isChoosingFile)
                        if importTask != nil {
                            ProgressView("Reading frames…")
                        } else if let importNotice {
                            Text(importNotice).foregroundStyle(.secondary)
                        }
                        if let notes = importedFrames?.notes, !notes.isEmpty {
                            DisclosureGroup("Import Notes (\(notes.count))", isExpanded: $showsImportNotes) {
                                ForEach(notes, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                            }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            StackCountRow(label: "Light Frames", value: "\(selectedFrames.count) of \(lightURLs.count) selected")
                            StackCountRow(label: "Output Files", value: "\(stackGroups.count) FITS \(stackGroups.count == 1 ? "file" : "files")")
                            if stackGroups.count > 1 {
                                Text(groupSummary).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if !lightURLs.isEmpty {
                            DisclosureGroup("Source Folders") {
                                ForEach(Array(Set(lightURLs.map { $0.deletingLastPathComponent() })).sorted(by: { $0.path < $1.path }), id: \.self) { folder in
                                    FolderPathControl(url: folder, label: "Light folder")
                                }
                            }
                        }
                    }
                    Section("Calibration") {
                        calibrationStatus
                        if calibrationSource == .masters, calibration.bias == nil, calibration.dark == nil, calibration.flat == nil {
                            Button("Add Calibration…") { setupTab = .calibration }
                                .buttonStyle(.link)
                        }
                    }
                    Section("Stacking Mode") {
                        Picker("Mode", selection: $options.canvasMode) {
                            ForEach(StackCanvasMode.allCases) { mode in Text(mode.title).tag(mode) }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: options.canvasMode) { _, mode in
                            options.selectCanvasMode(mode, keepingOverlap: overlapWasEdited)
                        }
                        Text(options.canvasMode == .expanded
                            ? "Combine overlapping fields into a larger image. Another light replaces the default reference when it cannot connect the panels."
                            : "Align exposures to a reference frame.")
                            .font(.caption).foregroundStyle(.secondary)
                        if options.canvasMode == .expanded {
                            let matchingAvailable = options.supportsMosaicBackgroundMatching
                            let correctionAvailable = matchingAvailable && matchesMosaicBackgrounds
                            let canShare = canShareMosaicCanvas
                            Toggle("Put every filter on one canvas", isOn: $sharesMosaicCanvas)
                                .disabled(!canShare)
                            Text(canShare
                                ? "Plan one canvas from every filter's lights, so the outputs have the same size and line up pixel for pixel. Planning reads every light once more."
                                : calibrationSource == .automatic
                                    ? "With graded per-light calibration each filter plans its own canvas."
                                    : "Only one output is planned for this part of the sky.")
                                .font(.caption).foregroundStyle(.secondary)
                            Toggle("Match panel backgrounds in overlaps", isOn: $matchesMosaicBackgrounds)
                                .disabled(!matchingAvailable)
                            Text(matchingAvailable
                                ? "Reduce visible seams between panels. Use flat-calibrated lights with similar gains. Temporary files use the output drive."
                                : "In Processing, choose Global or Local background normalization and enable Remove transients after stacking.")
                                .font(.caption).foregroundStyle(.secondary)
                            Toggle("Correct broad edge gradients", isOn: $correctsMosaicGradient)
                                .disabled(!correctionAvailable)
                            Text(correctionAvailable
                                ? "Correct a consistent brightness slope along an edge. Compare both settings when checking faint nebulosity."
                                : "Gradient correction requires panel background matching.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section("Frames") {
                        DisclosureGroup("Light Frames") {
                            HStack {
                                Text("\(selectedURLs.count) of \(lightURLs.count) lights selected")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Select All") {
                                    selectedURLs = Set(groupsPanelsAutomatically ? (panelAnalysis?.solved.map(\.url) ?? lightURLs) : lightURLs)
                                }
                                Button("Deselect All") {
                                    selectedURLs.removeAll()
                                }
                            }

                            TextField("Review filter for untagged lights", text: $reviewFilter, prompt: Text("Optional"))
                            Button("Review frame quality") { reviewingQuality = true }
                                .disabled(selectedURLs.isEmpty)
                            if !groupsPanelsAutomatically || panelAnalysis == nil {
                                List(lightURLs, id: \.self) { url in
                                    Toggle(isOn: selectedBinding(for: url)) {
                                        Text(url.lastPathComponent).lineLimit(1)
                                    }
                                }
                                .frame(height: min(150, max(60, CGFloat(lightURLs.count) * 26)))
                            }

                        }

                        DisclosureGroup("Sky Panels") {
                            Toggle("Group by sky position", isOn: $groupsPanelsAutomatically)
                            Text("Separate disconnected fields using plate solving.")
                                .font(.caption).foregroundStyle(.secondary)
                            if groupsPanelsAutomatically {
                                Button("Analyze Panels", action: analyzePanels)
                                    .disabled(selectedFrames.count < 2)
                                if let analysis = panelAnalysis {
                                    panelSelection(analysis)
                                }
                            }
                        }

                        if hasMultipleDetectedFilters {
                            Toggle("Split by filename filter", isOn: $splitByFilenameFilter)
                            Text("Recognizes L, R, G, B, Ha, OIII, S/SII, and H-beta; other filter names stay unchanged.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if stackGroups.count > 1 {
                                TextField("Output Name", text: $outputBaseName)
                            }
                        }

                        if !hasMultipleDetectedFilters && stackGroups.count > 1 {
                            TextField("Output Name", text: $outputBaseName)
                        }
                    }

                }
                .formStyle(.grouped)
                .tabItem { Text("Stack") }.tag(StackSetupTab.inputs)
                Form {
                    Section("Calibration Sources") {
                        Picker("Source", selection: $calibrationSource) {
                            ForEach(StackCalibrationSource.allCases) { source in
                                Text(source.title).tag(source)
                            }
                        }
                        if calibrationSource == .masters {
                            calibrationRow("Bias", selection: $calibration.bias)
                            calibrationRow("Dark", selection: $calibration.dark)
                            calibrationRow("Flat", selection: $calibration.flat)
                            Toggle(
                                "Override dark exposure",
                                isOn: $calibration.overridesDarkExposure
                            )
                            .disabled(calibration.dark == nil)
                            if calibration.overridesDarkExposure {
                                TextField(
                                    "Dark exposure (seconds)",
                                    value: $calibration.darkExposureSeconds,
                                    format: .number
                                )
                            }
                        } else {
                            HStack {
                                Text("Calibration Folder")
                                FolderPathControl(url: calibrationLibrary, label: "Calibration folder")
                                Button("Choose Folder…") { chooseCalibrationLibrary() }
                                    .accessibilityIdentifier("calibration.chooseFolder")
                                Button("Remove") { calibrationLibrary = nil }
                                    .disabled(calibrationLibrary == nil)
                                    .accessibilityLabel("Remove calibration folder")
                            }
                            HStack {
                                Text("\(providedCalibration.count) calibration files")
                                Spacer()
                                Button("Add Files…") { chooseCalibrationFiles() }
                                    .accessibilityIdentifier("calibration.addFiles")
                                Button("Remove All") { providedCalibration = [] }
                                    .disabled(providedCalibration.isEmpty)
                                    .accessibilityLabel("Remove all provided calibration files")
                            }
                            if !providedCalibration.isEmpty {
                                DisclosureGroup("Included Files") {
                                    ForEach(providedCalibration, id: \.self) { url in
                                        HStack {
                                            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                                            Spacer()
                                            Button { providedCalibration.removeAll { $0 == url } } label: { Image(systemName: "minus.circle") }
                                                .buttonStyle(.borderless)
                                                .accessibilityLabel("Remove \(url.lastPathComponent) from calibration")
                                        }
                                    }
                                }
                            }
                            Picker("Flats", selection: $libraryModel.preferences.flatAssociation) {
                                ForEach(LibraryAssociation.allCases) { Text($0.title).tag($0) }
                            }
                            Picker("Darks", selection: $libraryModel.preferences.darkAssociation) {
                                ForEach(LibraryAssociation.allCases) { Text($0.title).tag($0) }
                            }
                            calibrationStatus
                            Picker("Incomplete Lights", selection: $libraryModel.preferences.incomplete) {
                                Text("Stop and Review").tag("stop")
                                Text("Exclude from Stack").tag("exclude")
                                Text("Use Available Calibration").tag("keep")
                            }
                            Text("Settings are saved when stacking starts.")
                                .font(.caption).foregroundStyle(.secondary)
                            CalibrationLibrarySettingsView(model: libraryModel)

                        }
                    }

                }
                .formStyle(.grouped)
                .tabItem { Text("Calibration") }.tag(StackSetupTab.calibration)
                Form {
                    Section("Registration Reference") {
                        ForEach(stackGroups) { group in
                            Picker(
                                stackGroups.count == 1 ? "Channel Reference" : "\(group.title) Channel Reference",
                                selection: referenceBinding(for: group)
                            ) {
                                if usesDefaultMosaicReference {
                                    Text(usesPrestackedPanels ? "Central solved panel" : "Newest capture")
                                        .tag(nil as URL?)
                                }
                                ForEach(group.inputs, id: \.self) { url in
                                    Text(url.lastPathComponent).tag(Optional(url))
                                }
                            }
                            .disabled(group.inputs.isEmpty || automaticReferenceGroups.contains(group.id))
                            Toggle("Choose \(group.title) channel reference automatically", isOn: Binding(
                                get: { automaticReferenceGroups.contains(group.id) },
                                set: { enabled in
                                    if enabled { automaticReferenceGroups.insert(group.id) }
                                    else { automaticReferenceGroups.remove(group.id) }
                                }))
                        }

                        Text("Automatic selection scores the selected lights when stacking starts. With a shared alignment image, it tries up to five ranked lights until one aligns.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(groupSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Text("Alignment Image")
                            Spacer()
                            Button(referenceImage?.lastPathComponent ?? "Choose…") {
                                isChoosingFile = true
                                Task { @MainActor in
                                    if let selected = await StackFilePanels.chooseCalibration(
                                        directory: lightURLs.first?.deletingLastPathComponent(),
                                        message: "Choose a FITS or XISF image to set the common alignment grid.") {
                                        referenceImage = selected
                                    }
                                    isChoosingFile = false
                                }
                            }
                            .lineLimit(1)
                            .accessibilityLabel("Choose shared alignment image")
                            .disabled(options.canvasMode == .expanded)
                            if referenceImage != nil {
                                Button("Clear") { referenceImage = nil }
                            }
                        }
                        Text(referenceImage == nil
                            ? (options.canvasMode == .expanded
                                ? (sharesCanvas
                                    ? "Filters share one expanding canvas. Each channel reference anchors its own normalization."
                                    : "Each channel reference anchors its expanding canvas and normalization.")
                                : "Each channel reference sets its stack's grid and normalization. Choose a shared alignment image to put every filter on the same grid.")
                            : "The alignment image supplies bounds and coordinates; each channel light supplies its own brightness and noise scale. The alignment image contributes no pixels unless it is also selected as a light. Use matching mono or color data at the same image scale.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section("Stack") {
                        StackProcessingOptionsView(options: $options)
                        if options.canvasMode == .fixed {
                            Toggle("Learn sensor defects from dithered lights", isOn: $options.learnsFixedDefects)
                                .disabled(!canLearnSensorDefects)
                                .accessibilityIdentifier("stack.learnDefects")
                            Text("Finds hot and dead pixels that stay put while the stars move, and repairs them in every light. Needs at least three dithered lights and no master dark or automatic calibration.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Picker("Normalization", selection: $options.normalization) {
                            ForEach(StackNormalizationMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        if options.usesLocalTiles {
                            Picker("Tile Size", selection: $options.localTileSize) {
                                ForEach([64, 128, 256, 512], id: \.self) { size in
                                    Text("\(size) px").tag(size)
                                }
                            }
                        }

                        Picker("Sample Rejection", selection: $options.rejection) {
                            ForEach(StackRejectionMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        if options.rejection == .deltaSigma {
                            LabeledContent("Sigma Limits") {
                                HStack {
                                    TextField("Low", value: $options.sigmaLow, format: .number)
                                        .frame(width: 70)
                                    Text("low")
                                        .foregroundStyle(.secondary)
                                    TextField("High", value: $options.sigmaHigh, format: .number)
                                        .frame(width: 70)
                                    Text("high")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Stepper(
                                "Warmup frames: \(options.rejectionWarmup)",
                                value: $options.rejectionWarmup,
                                in: 2...100
                            )
                        }

                        Toggle("Remove transients after stacking", isOn: $options.removesTransients)
                        Text("Runs three passes over accepted frames to reject satellite "
                            + "trails that live rejection kept in the first frames.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    DisclosureGroup("Registration and Canvas Limits", isExpanded: $showsAdvancedOptions) {
                        if options.canvasMode == .expanded {
                            Toggle("Learn sensor defects from dithered lights", isOn: $options.learnsMosaicDefects)
                                .disabled(!canLearnSensorDefects)
                            Toggle("Automatic Canvas Memory Limit", isOn: Binding(
                                get: { options.maximumCanvasMegasamples == nil },
                                set: { automatic in
                                    options.maximumCanvasMegasamples = automatic ? nil : lastManualCanvasLimit
                                }
                            ))
                            if options.maximumCanvasMegasamples != nil {
                                TextField("Canvas Limit (million samples)", value: Binding(
                                    get: { lastManualCanvasLimit },
                                    set: { limit in
                                        lastManualCanvasLimit = limit
                                        options.maximumCanvasMegasamples = limit
                                    }
                                ), format: .number)
                            }
                            Text("The automatic limit budgets 75% of estimated available memory at 40 bytes per sample, or 60 when filters share a canvas. Each pixel uses one sample per channel.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        TextField(
                            "Maximum RMS (pixels)",
                            value: $options.maximumRegistrationRMS,
                            format: .number
                        )
                        TextField(
                            "Drift Floor (pixels)",
                            value: $options.maximumDriftPixels,
                            format: .number
                        )
                        TextField(
                            "Maximum Drift Fraction",
                            value: $options.maximumDriftFraction,
                            format: .number
                        )
                        TextField(
                            "Minimum Overlap",
                            value: Binding(get: { options.minimumOverlap }, set: { options.minimumOverlap = $0; overlapWasEdited = true }),
                            format: .number
                        )
                    }

                }
                .formStyle(.grouped)
                .tabItem { Text("Processing") }.tag(StackSetupTab.processing)
                Group {
                    if libraryModel.review != nil {
                        CalibrationLibraryReviewView(model: libraryModel, library: calibrationLibrary, lights: libraryLights,
                            provided: providedCalibration, accessURLs: allAccessURLs, onDone: { setupTab = .inputs })
                    } else {
                        ContentUnavailableView("No Calibration Review", systemImage: "checklist",
                            description: Text("Add calibration files to view grades and matches."))
                    }
                }
                .tabItem { Text("Review") }.tag(StackSetupTab.review)
            }
            .padding(.horizontal, 12)
            .toggleStyle(.checkbox)
            .disabled(isChoosingFile)
            if let status = StackSetupStatus(error: coordinator.errorMessage, validation: setupValidationMessage,
                notice: preparationNotice ?? coordinator.cancellationMessage) {
                Label(status.message, systemImage: status.symbol)
                    .font(.callout).foregroundStyle(status.isFailure ? Color.red : Color.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8)
            }

            Divider()

            HStack {
                if let importTask {
                    Button("Cancel Import", role: .cancel) { importTask.cancel() }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button("Cancel", role: .cancel) { onClose() }
                        .disabled(isChoosingFile)
                        .keyboardShortcut(.cancelAction)
                }
                Spacer()
                Button("Stack…") {
                    chooseOutputAndStart()
                }
                .keyboardShortcut(.defaultAction)
                .help("Choose where to save the stack")
                .accessibilityIdentifier("stack.start")
                .disabled(setupValidationMessage != nil || isChoosingFile)
            }
            .padding(16)
        }
    }

    @ViewBuilder private var calibrationStatus: some View {
        if calibrationSource == .automatic {
            if calibrationLibrary == nil && providedCalibration.isEmpty {
                Text("No calibration files selected.").foregroundStyle(.secondary)
            } else if libraryLights.isEmpty {
                Text("Select at least two light frames.").foregroundStyle(.secondary)
            } else if let error = libraryModel.error {
                Label("Analysis Failed", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(error).font(.caption).textSelection(.enabled)
                Button("Try Again") { analyzeCalibration() }
                    .disabled(libraryLights.isEmpty || (calibrationLibrary == nil && providedCalibration.isEmpty))
            } else if libraryModel.busy || libraryModel.stale {
                ProgressView("Matching calibration…")
            } else if let review = libraryModel.review {
                let incomplete = review.missing.filter { $0 }.count
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Status") {
                        Label(incomplete == 0 ? "Matched" : "Incomplete",
                            systemImage: incomplete == 0 ? "checkmark.circle" : "exclamationmark.circle")
                    }
                    LabeledContent("Calibration Frames", value: review.frames.count.formatted())
                    LabeledContent("Matched Lights", value: "\(review.missing.count - incomplete) of \(review.missing.count)")
                    if !review.warnings.isEmpty {
                        LabeledContent("Warnings", value: review.warnings.count.formatted())
                    }
                }
                .accessibilityElement(children: .contain)
                Button("Review Matches") { setupTab = .review }
                    .buttonStyle(.link)
                    .help("Inspect calibration grades and assignments")
                if incomplete > 0 {
                    Button("Calibration Settings…") { setupTab = .calibration }
                        .buttonStyle(.link)
                }
            }
        } else {
            let count = [calibration.bias, calibration.dark, calibration.flat].compactMap { $0 }.count
            LabeledContent("Masters", value: count == 0 ? "None" : "\(count) selected")
        }
    }

    private var progressView: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 42))
                .foregroundStyle(.tint)
            Text(progressTitle)
                .font(.title2.weight(.semibold))

            if isPreparingCalibration {
                ProgressView()
                    .controlSize(.large)
                Text(preparationMessage)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .frame(maxWidth: 440)
                    .foregroundStyle(.secondary)
            } else if let progress = coordinator.progress {
                if let fraction = progress.fractionCompleted {
                    ProgressView(value: fraction)
                        .frame(width: 360)
                } else {
                    ProgressView()
                        .controlSize(.large)
                }
                Text(progress.message)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 440)
                Text(
                    "\(progress.completedFrames) of \(progress.totalFrames) frames · "
                    + "\(progress.acceptedFrames) accepted · \(progress.rejectedFrames) rejected"
                )
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button(coordinator.isCancelling ? "Stopping…" : "Cancel") {
                if isPreparingCalibration {
                    preparationTask?.cancel()
                } else {
                    coordinator.cancel()
                }
            }
            .disabled(coordinator.isCancelling)
            .keyboardShortcut(.cancelAction)
            .padding(.bottom, 20)
        }
        .padding(28)
    }

    private var progressTitle: String {
        if isPreparingCalibration { return "Preparing Stack" }
        return coordinator.isCancelling ? "Stopping…" : "Stacking Images"
    }

    private var selectedFrames: [URL] {
        lightURLs.filter(selectedURLs.contains)
    }

    private var hasMultipleDetectedFilters: Bool {
        ImageStackGrouping.hasMultipleDetectedFilters(in: lightURLs)
    }

    private var stackGroups: [ImageStackGroup] {
        guard !selectedFrames.isEmpty else { return [] }
        if groupsPanelsAutomatically {
            return panelAnalysis?.selectedGroups(selectedFrames, splitByFilter: splitByFilenameFilter) ?? []
        }
        return ImageStackGrouping.groups(
            for: selectedFrames,
            splitByFilter: splitsSelectedFramesByFilter
        )
    }

    private var splitsSelectedFramesByFilter: Bool {
        splitByFilenameFilter
            && ImageStackGrouping.hasMultipleDetectedFilters(in: selectedFrames)
    }

    // Outputs of one sky field can share a canvas. Without sky grouping the
    // selected lights are one mosaic, so every filter output can.
    private var canShareMosaicCanvas: Bool {
        options.canvasMode == .expanded && calibrationSource != .automatic
            && ImageStackGrouping.canShareCanvas(stackGroups)
    }

    private var sharesCanvas: Bool { sharesMosaicCanvas && canShareMosaicCanvas }

    private var groupSummary: String {
        stackGroups.map { "\($0.title): \($0.inputs.count)" }.joined(separator: " · ")
    }

    private var setupValidationMessage: String? {
        if groupsPanelsAutomatically {
            guard panelAnalysis != nil else { return "Solve and group selected lights before stacking." }
            guard !stackGroups.isEmpty else { return "Choose lights from a solved panel." }
        }
        if options.canvasMode == .expanded, referenceImage != nil {
            return "Clear the shared alignment image before using an expanded canvas."
        }
        guard selectedFrames.count >= 2 else { return "Select at least two light frames." }
        if let group = stackGroups.first(where: { $0.inputs.count < 2 }) {
            return "\(group.title) needs at least two selected frames."
        }
        if options.canvasMode == .fixed, options.learnsFixedDefects, canLearnSensorDefects,
            let group = stackGroups.first(where: { $0.inputs.count < ImageStackRequest.minimumDefectLights }) {
            return "\(group.title) needs at least three dithered lights to learn sensor defects."
        }
        if stackGroups.count > 1 {
            let baseName = outputBaseName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !baseName.isEmpty, !baseName.contains("/"), !baseName.contains(":") else {
                return "Enter a valid output base name."
            }
        }
        if calibrationSource == .automatic {
            if calibrationLibrary == nil && providedCalibration.isEmpty { return "Choose calibration files or a library folder." }
            if let error = libraryModel.error { return "Calibration analysis failed: " + error }
            if libraryModel.busy { return "Matching calibration…" }
            guard let review = libraryModel.review, !libraryModel.stale else { return "Updating calibration…" }
            if libraryModel.preferences.incomplete == "stop", review.missing.contains(true) { return "Some light frames have incomplete calibration." }
            if libraryModel.preferences.incomplete == "exclude" {
                for group in stackGroups {
                    let count = group.inputs.filter { url in
                        guard let index = libraryLights.firstIndex(of: url) else { return false }
                        return review.missing.indices.contains(index) && !review.missing[index]
                    }.count
                    if count < 2 { return "\(group.title) needs at least two lights with complete calibration." }
                }
            }
            return options.validationMessage
        }
        return options.validationMessage ?? calibration.validationMessage(for: selectedFrames)
    }

    private func selectedBinding(for url: URL) -> Binding<Bool> {
        Binding(
            get: { selectedURLs.contains(url) },
            set: { selected in
                if selected {
                    selectedURLs.insert(url)
                } else {
                    selectedURLs.remove(url)
                }
            }
        )
    }

    private func referenceBinding(for group: ImageStackGroup) -> Binding<URL?> {
        Binding(
            get: {
                if let reference = referenceURLs[group.id], group.inputs.contains(reference) {
                    return reference
                }
                return usesDefaultMosaicReference ? nil : group.inputs.first
            },
            set: { referenceURLs[group.id] = $0 }
        )
    }

    private func orderedInputs(for group: ImageStackGroup) -> [URL] {
        guard let reference = referenceBinding(for: group).wrappedValue else { return group.inputs }
        return [reference] + group.inputs.filter { $0 != reference }
    }

    private func mosaicReference(for group: ImageStackGroup, available: [URL]) -> URL? {
        if let reference = referenceBinding(for: group).wrappedValue, available.contains(reference) {
            return reference
        }
        return nil
    }

    @ViewBuilder
    private func calibrationRow(_ title: String, selection: Binding<URL?>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button(selection.wrappedValue?.lastPathComponent ?? "Choose…") {
                chooseCalibration(selection: selection)
            }
            .lineLimit(1)
            .accessibilityLabel("Choose \(title.lowercased()) master")
            if selection.wrappedValue != nil {
                Button {
                    selection.wrappedValue = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .help("Remove \(title.lowercased()) master")
                .accessibilityLabel("Remove \(title.lowercased()) master")
            }
        }
    }

    private func chooseCalibration(selection: Binding<URL?>) {
        isChoosingFile = true
        Task { @MainActor in
            selection.wrappedValue = await StackFilePanels.chooseCalibration(
                directory: lightURLs.first?.deletingLastPathComponent()
            )
            isChoosingFile = false
        }
    }

    private func importFrames() async {
        guard importedFrames == nil else { return }
        let urls = urls, accessURLs = sourceAccessURLs
        let worker = Task.detached(priority: .userInitiated) { try StackInputService.classify(urls, accessURLs: accessURLs) }
        do {
            let frames = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            importedFrames = frames
            selectedURLs = Set(frames.lights)
            providedCalibration = frames.calibration
            if !frames.calibration.isEmpty { calibrationSource = .automatic }
        } catch is CancellationError { }
        catch { importedFrames = .init(notes: [error.localizedDescription]) }
    }

    private func addFrames(_ kind: StackFrameImportKind) {
        guard !isChoosingFile else { return }
        isChoosingFile = true
        importTask = Task { @MainActor in
            defer { isChoosingFile = false; importTask = nil }
            do {
                let existingKind = importedFrames?.kind ?? .empty
                guard let incoming = try await frameImporter.choose(kind, existingKind: existingKind) else { return }
                try Task.checkCancellation()
                importedSources += incoming.sources
                var frames = importedFrames ?? StackInputSelection()
                let added = frames.append(incoming.frames)
                importedFrames = frames
                selectedURLs.formUnion(added.lights)
                if !added.lights.isEmpty, groupsPanelsAutomatically {
                    panelAnalysis = nil
                }
                var existing = Set(providedCalibration.map { $0.standardizedFileURL.resolvingSymlinksInPath() })
                // A removed calibration frame may be explicitly added again.
                let calibrationFiles = incoming.frames.calibration.filter {
                    existing.insert($0.standardizedFileURL.resolvingSymlinksInPath()).inserted
                }
                providedCalibration += calibrationFiles
                if !calibrationFiles.isEmpty { calibrationSource = .automatic }
                showsImportNotes = !incoming.frames.notes.isEmpty
                importNotice = added.lights.isEmpty && calibrationFiles.isEmpty
                    ? "No new light or calibration frames."
                    : nil
            } catch is CancellationError {
                importNotice = "Import cancelled."
            } catch {
                importNotice = error.localizedDescription
            }
        }
    }

    private func analyzeCalibration() {
        guard calibrationSource == .automatic, !libraryLights.isEmpty,
              calibrationLibrary != nil || !providedCalibration.isEmpty else { libraryModel.invalidate(); return }
        libraryModel.analyze(library: calibrationLibrary, lights: libraryLights, provided: providedCalibration, accessURLs: allAccessURLs, debounce: true)
    }

    private func chooseCalibrationFiles() {
        isChoosingFile = true
        Task { @MainActor in
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = true
            panel.message = "Choose raw calibration frames or masters. FITS/XISF headers identify bias, dark, dark-flat and flat frames."
            let chosen: [URL] = await withCheckedContinuation { continuation in
                panel.begin { response in continuation.resume(returning: response == .OK ? panel.urls : []) }
            }
            frameImporter.retain(chosen)
            importedSources += chosen
            var seen = Set(providedCalibration.map { $0.standardizedFileURL.resolvingSymlinksInPath() })
            providedCalibration += chosen.filter { seen.insert($0.standardizedFileURL.resolvingSymlinksInPath()).inserted }
            isChoosingFile = false
        }
    }

    private func chooseCalibrationLibrary() {
        isChoosingFile = true
        Task { @MainActor in
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.directoryURL = calibrationLibrary
                ?? lightURLs.first?.deletingLastPathComponent()
            panel.message = "Choose a library containing raw bias, dark, "
                + "dark-flat, and flat frames."
            panel.prompt = "Choose"
            let url: URL? = await withCheckedContinuation { continuation in
                panel.begin { response in
                    continuation.resume(returning: response == .OK ? panel.url : nil)
                }
            }
            if let url {
                frameImporter.retain([url])
                calibrationLibrary = url
            }
            isChoosingFile = false
        }
    }

    private func chooseOutputAndStart() {
        guard setupValidationMessage == nil else { return }
        isChoosingFile = true
        Task { @MainActor in
            if groupsPanelsAutomatically, let analysis = panelAnalysis {
                let inputs = selectedFrames
                let unchanged = await Task.detached { analysis.sourcesUnchanged(inputs) }.value
                guard unchanged else {
                    isChoosingFile = false
                    preparationNotice = "A selected source changed. Solve and group it again."
                    return
                }
            }
            let groups = stackGroups
            let outputSelection = await StackFilePanels.chooseOutputs(
                for: groups,
                splitByFilter: groups.count > 1,
                baseName: outputBaseName.trimmingCharacters(in: .whitespacesAndNewlines),
                directory: lightURLs.first?.deletingLastPathComponent()
            )
            isChoosingFile = false
            guard let outputSelection else { return }
            preparationNotice = nil

            guard calibrationSource == .automatic
            else {
                startBatch(makeJobs(
                    groups: groups,
                    outputSelection: outputSelection,
                    calibrationsByGroup: [:]))
                return
            }

            isPreparingCalibration = true
            preparationMessage = "Inspecting target light headers…"
            preparationTask = Task { @MainActor in
                ImageRenderQueue.suspendThumbnailWork()
                defer { ImageRenderQueue.resumeThumbnailWork() }
                do {
                    guard let reviewed = libraryModel.review, !libraryModel.stale else {
                        throw ImageStackError.invalidRequest("Analyze calibration again before stacking.")
                    }
                    let lights = libraryLights
                    let preferences = libraryModel.preferences
                    preparationMessage = "Building reviewed calibration masters…"
                    var execution = LibraryRequest(operation: "execute", library: calibrationLibrary, lights: lights,
                        provided: providedCalibration, preferences: preferences, reviewKey: reviewed.reviewKey)
                    execution.accessURLs += allAccessURLs
                    let prepared = try await CalibrationLibraryService.perform(execution)
                    let plan = LibraryPreparedPlan(review: prepared, originalPaths: lights.map(\.path), accessURLs: execution.accessURLs)
                    let jobs = try makeLibraryJobs(groups: groups, outputSelection: outputSelection, plan: plan,
                        excludeIncomplete: preferences.incomplete == "exclude")
                    isPreparingCalibration = false
                    let newWarnings = prepared.warnings.filter { !reviewed.warnings.contains($0) }
                    if newWarnings.isEmpty {
                        startBatch(jobs)
                    } else {
                        pendingJobs = jobs
                        pendingFlatReviews = []
                        pendingWarnings = newWarnings
                    }
                } catch is CancellationError {
                    isPreparingCalibration = false
                    preparationNotice = "Calibration preparation was cancelled."
                } catch {
                    isPreparingCalibration = false
                    preparationNotice = error.localizedDescription
                }
            }
        }
    }

    private var libraryLights: [URL] { stackGroups.flatMap { orderedInputs(for: $0) } }

    private func makeLibraryJobs(groups: [ImageStackGroup], outputSelection: StackFilePanels.OutputSelection,
        plan: LibraryPreparedPlan, excludeIncomplete: Bool) throws -> [ImageStackJob] {
        try zip(groups, outputSelection.outputs).map { group, output in
            let inputs = try plan.preparedInputs(orderedInputs(for: group), excludeIncomplete: excludeIncomplete)
            guard inputs.count >= 2 else { throw ImageStackError.invalidRequest("\(group.title) needs two usable lights after calibration exclusions.") }
            return ImageStackJob(group: group, request: ImageStackRequest(inputs: inputs, output: output,
                outputAccessURL: outputSelection.accessURL, options: stackOptions, calibration: ImageStackCalibration(),
                referenceImage: referenceImage, choosesReferenceAutomatically: automaticReferenceGroups.contains(group.id),
                mosaicReference: mosaicReference(for: group, available: inputs), inputsArePrestacked: usesPrestackedPanels,
                additionalProtectedSources: protectedSources, libraryPlan: plan))
        }
    }

    private var stackOptions: ImageStackOptions {
        var snapshot = options
        snapshot.useGPU = StackingPreferences.usesGPU()
        snapshot.gpuBudgetMiB = StackingPreferences.gpuBudgetMiB()
        snapshot.matchesMosaicBackgrounds = matchesMosaicBackgrounds && options.supportsMosaicBackgroundMatching
        snapshot.correctsMosaicGradient = correctsMosaicGradient && snapshot.matchesMosaicBackgrounds
        return snapshot
    }

    private func makeJobs(
        groups: [ImageStackGroup],
        outputSelection: StackFilePanels.OutputSelection,
        calibrationsByGroup: [String: ImageStackCalibration]
    ) -> [ImageStackJob] {
        let shares = sharesMosaicCanvas && options.canvasMode == .expanded && calibrationSource != .automatic
        return zip(groups, outputSelection.outputs).map { group, output in
            ImageStackJob(
                group: group,
                request: ImageStackRequest(
                    inputs: orderedInputs(for: group),
                    output: output,
                    outputAccessURL: outputSelection.accessURL,
                    options: stackOptions,
                    calibration: calibrationsByGroup[group.id]
                        ?? (calibrationSource == .automatic
                            ? ImageStackCalibration()
                            : calibration),
                    referenceImage: referenceImage,
                    choosesReferenceAutomatically: automaticReferenceGroups.contains(group.id),
                    mosaicReference: mosaicReference(for: group, available: group.inputs),
                    inputsArePrestacked: usesPrestackedPanels,
                    additionalProtectedSources: protectedSources,
                    sharedCanvasKey: shares ? group.canvasKey ?? "" : nil
                )
            )
        }
    }

    private func startBatch(_ jobs: [ImageStackJob]) {
        if groupsPanelsAutomatically,
            panelAnalysis?.sourcesUnchanged(selectedFrames) != true {
            preparationNotice = "A selected source changed. Solve and group it again."
            return
        }
        if calibrationSource == .automatic { libraryModel.commitPreferences() }
        coordinator.start(
            request: ImageStackBatchRequest(jobs: jobs),
            onSuccess: { result in
                onClose()
                onComplete(result)
            }
        )
    }


}

@MainActor
enum StackFilePanels {
    @MainActor static func present(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                panel.begin { continuation.resume(returning: $0) }
            }
        } onCancel: {
            Task { @MainActor in panel.cancel(nil) }
        }
    }

    struct OutputSelection {
        let outputs: [URL]
        let accessURL: URL
    }

    static func chooseOutputs(
        for groups: [ImageStackGroup],
        splitByFilter: Bool,
        baseName: String,
        directory: URL?
    ) async -> OutputSelection? {
        if splitByFilter {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            panel.directoryURL = directory
            panel.message = "Choose a folder for the filter stacks."
            panel.prompt = "Choose"
            let outputDirectory: URL? = await withCheckedContinuation { continuation in
                panel.begin { response in
                    continuation.resume(returning: response == .OK ? panel.url : nil)
                }
            }
            guard let outputDirectory else { return nil }
            let accessedDirectory = outputDirectory.startAccessingSecurityScopedResource()
            defer {
                if accessedDirectory {
                    outputDirectory.stopAccessingSecurityScopedResource()
                }
            }
            let outputs = groups.map { group in
                outputDirectory.appendingPathComponent(
                    "\(baseName)-\(group.filenameSuffix).fits"
                )
            }
            let existing = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
            guard existing.isEmpty || confirmReplacing(existing) else { return nil }
            return OutputSelection(outputs: outputs, accessURL: outputDirectory)
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.fits]
        panel.canCreateDirectories = true
        panel.directoryURL = directory
        panel.nameFieldStringValue = "stacked.fits"
        panel.message = "Save the unstretched 32-bit floating-point FITS stack."
        panel.prompt = "Stack"
        let baseURL: URL? = await withCheckedContinuation { continuation in
            panel.begin { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
        }
        guard let baseURL else { return nil }

        return OutputSelection(outputs: [baseURL], accessURL: baseURL)
    }

    private static func confirmReplacing(_ urls: [URL]) -> Bool {
        let alert = NSAlert()
        alert.messageText = urls.count == 1
            ? "Replace Existing Stack?"
            : "Replace Existing Stacks?"
        alert.informativeText = urls.map(\.lastPathComponent).joined(separator: "\n")
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func chooseCalibration(directory: URL?, message: String = "Choose an integrated calibration master.") async -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.fits, .xisf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = directory
        panel.message = message
        return await withCheckedContinuation { continuation in
            panel.begin { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
        }
    }
}
