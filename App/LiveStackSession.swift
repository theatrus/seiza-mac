import CoreGraphics
import Foundation

enum LiveStackSessionError: LocalizedError {
    case core(String)
    case invalidState(String)
    case closed

    var errorDescription: String? {
        switch self {
        case .core(let message), .invalidState(let message):
            return message
        case .closed:
            return "The live-stack session is closed."
        }
    }
}

/// The authoritative native description of a live stacker, returned by
/// `seiza_live_stacker_state_json` and persisted beside every checkpoint.
struct LiveStackNativeState: Codable, Equatable, Sendable {
    struct ReferenceFrame: Codable, Equatable, Sendable {
        var role: String
        var isMaster = false
        var signature = CalibrationFrameSignature()
        var calibrationState = CalibrationFrameState()
    }

    var schemaVersion: Int
    var coreVersion: String
    var configurationFingerprint: String
    var width: Int
    var height: Int
    var channels: Int
    var acceptedFrames: Int
    var rejectedFrames: Int
    var inputMode: String
    var inputPaths: [String]
    var referenceFrame: ReferenceFrame? = nil
    var referenceIntegrated: Bool? = nil
    var referenceImagePath: String? = nil
    /// Why the stack cannot be integrated again from its source files, or
    /// nil when it can. Older cores and manifests omit the field.
    var reintegrationUnavailable: String? = nil

    var protectedSources: [URL] {
        (inputPaths + [referenceImagePath].compactMap { $0 }).map { URL(fileURLWithPath: $0) }
    }

    var isValidFromCore: Bool {
        schemaVersion == 1
            && !coreVersion.trimmingCharacters(in: .whitespaces).isEmpty
            && width > 0 && height > 0
            && (channels == 1 || channels == 3)
            && (acceptedFrames > 0 || (acceptedFrames == 0
                && referenceIntegrated == false))
            && (referenceImagePath.map { !$0.trimmingCharacters(in: .whitespaces).isEmpty
                && referenceIntegrated == false } ?? true)
            && rejectedFrames >= 0
            && configurationFingerprint.count == 64
            && configurationFingerprint.allSatisfy { character in
                character.isNumber || ("a"..."f").contains(String(character))
            }
            && (inputMode == "calibrate-and-prepare" || inputMode == "prepared-only")
            && inputPaths.allSatisfy {
                !$0.trimmingCharacters(in: .whitespaces).isEmpty
            }
    }

    /// True when the persisted manifest expectation and a freshly reopened
    /// context describe the same checkpoint. A reference frame recorded in
    /// the manifest must match; a newer core adding the field to an older
    /// manifest is tolerated.
    func describesSameCheckpoint(_ actual: LiveStackNativeState) -> Bool {
        guard schemaVersion == actual.schemaVersion,
            width == actual.width,
            height == actual.height,
            channels == actual.channels,
            acceptedFrames == actual.acceptedFrames,
            rejectedFrames == actual.rejectedFrames,
            inputMode == actual.inputMode,
            configurationFingerprint == actual.configurationFingerprint,
            inputPaths.count == actual.inputPaths.count
        else { return false }
        if let referenceFrame, referenceFrame != actual.referenceFrame {
            return false
        }
        if StackInputProtection.referenceIdentity(referenceImagePath) != StackInputProtection.referenceIdentity(actual.referenceImagePath) {
            return false
        }
        if let referenceIntegrated, referenceIntegrated != actual.referenceIntegrated { return false }
        for (expected, present) in zip(inputPaths, actual.inputPaths)
        where !LiveStackPath.equals(expected, present) {
            return false
        }
        return true
    }
}

struct LiveStackSessionCounts: Equatable, Sendable {
    var acceptedFrames: Int
    var rejectedFrames: Int
}

/// The outcome of offering one file to the native stacker. A nil disposition
/// means the file itself could not be read — a retryable I/O condition, not
/// a native rejection.
struct LiveStackPushOutcome: Sendable {
    var disposition: ImageStackDisposition?
    var nativeError: String?
}

/// A bounded autostretched render of the live accumulator.
struct LiveStackPreview: Sendable {
    let rgba: Data
    let width: Int
    let height: Int

    func makeCGImage() -> CGImage? {
        SeizaCore.makeRGBA8Image(
            data: rgba, width: width, height: height, shouldInterpolate: true)
    }
}

/// A lightweight export of the accumulator that stays valid while ingestion
/// continues. Owns only the copied mean and output metadata.
final class LiveStackExportSnapshot: @unchecked Sendable {
    private var pointer: OpaquePointer?
    let acceptedFrames: Int
    private let protectedSources: [URL]

    fileprivate init(pointer: OpaquePointer, acceptedFrames: Int, protectedSources: [URL]) {
        self.pointer = pointer
        self.acceptedFrames = acceptedFrames
        self.protectedSources = protectedSources
    }

    func writeFITS(to path: String) throws {
        guard let pointer else { throw LiveStackSessionError.closed }
        try StackInputProtection.validate(output: URL(fileURLWithPath: path), sources: protectedSources)
        try LiveStackAtomicFITS.write(to: path) { stagingPath, errorPointer in
            stagingPath.withCString { staging in
                seiza_stack_export_snapshot_write_fits(pointer, staging, &errorPointer)
            }
        }
    }

    func free() {
        if let pointer {
            seiza_stack_export_snapshot_free(pointer)
        }
        pointer = nil
    }

    deinit {
        free()
    }
}

/// The finished accumulator produced by consuming the live stacker.
final class LiveStackFinishedSnapshot: @unchecked Sendable {
    private var pointer: OpaquePointer?

    private let protectedSources: [URL]

    fileprivate init(pointer: OpaquePointer, protectedSources: [URL]) {
        self.pointer = pointer
        self.protectedSources = protectedSources
    }

    var acceptedFrames: Int {
        pointer.map { Int(seiza_stack_snapshot_accepted_frames($0)) } ?? 0
    }

    var rejectedFrames: Int {
        pointer.map { Int(seiza_stack_snapshot_rejected_frames($0)) } ?? 0
    }

    func readCoverage(cancellation: ImageStackCancellation) throws -> MosaicCoverage? {
        guard let pointer else { throw LiveStackSessionError.closed }
        return try MosaicCoverage.read(pointer, cancellation: cancellation)
    }

    func writeFITS(to path: String) throws {
        guard let pointer else { throw LiveStackSessionError.closed }
        try StackInputProtection.validate(output: URL(fileURLWithPath: path), sources: protectedSources)
        try LiveStackAtomicFITS.write(to: path) { stagingPath, errorPointer in
            stagingPath.withCString { staging in
                seiza_stack_snapshot_write_fits(pointer, staging, &errorPointer)
            }
        }
    }

    func free() {
        if let pointer {
            seiza_stack_snapshot_free(pointer)
        }
        pointer = nil
    }

    deinit {
        free()
    }
}

/// One step of a transient-removing reintegration: `pass` is 0 while the
/// core estimates statistics and 1 while it integrates; `index` is the
/// zero-based frame within `count` admitted frames.
struct LiveStackReintegrationProgress: Sendable, Equatable {
    let pass: Int
    let index: Int
    let count: Int

    static let passCount = 3

    var fractionCompleted: Double {
        guard count > 0 else { return 0 }
        let done = Double(pass * count + index)
        return min(max(done / Double(Self.passCount * count), 0), 1)
    }

    var message: String {
        "Removing transients: pass \(pass + 1) of \(Self.passCount), "
            + "frame \(index + 1) of \(count)"
    }
}

private final class ReintegrateProgressSink {
    let handler: (LiveStackReintegrationProgress) -> Void

    init(handler: @escaping (LiveStackReintegrationProgress) -> Void) {
        self.handler = handler
    }
}

private let reintegrateProgressCallback: @convention(c) (
    UInt32,
    Int,
    Int,
    UnsafeMutableRawPointer?
) -> Void = { pass, index, count, context in
    guard let context else { return }
    let sink = Unmanaged<ReintegrateProgressSink>.fromOpaque(context)
        .takeUnretainedValue()
    sink.handler(LiveStackReintegrationProgress(
        pass: Int(pass), index: index, count: count))
}

/// Blocking wrappers over the native reintegration call, shared by the live
/// session and the one-shot directory stacker. The caller must hold the
/// stacker exclusively for the duration of each call.
enum LiveStackReintegration {
    /// Reads the core's reason the stack cannot be replayed, or nil when it
    /// can.
    static func unavailableReason(_ handle: OpaquePointer) throws -> String? {
        try LiveStackNativeSession.decodeState(handle).reintegrationUnavailable
    }

    static func retainFrames(_ handle: OpaquePointer, directory: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard directory.withCString({ seiza_live_stacker_retain_frames_for_reintegration(handle, $0, &error) }) else {
            throw LiveStackSessionError.core(
                CalibrationService.takeOwnedError(&error, fallback: "Could not reserve mosaic scratch storage."))
        }
        CalibrationService.discardError(&error)
    }

    /// Consumes the stacker before allocating the larger replay snapshot.
    static func finish(
        _ handle: inout OpaquePointer?, directory: String, lowSigma: Double,
        highSigma: Double, cancel: CalibrationCancelSignal?,
        progress: (LiveStackReintegrationProgress) -> Void
    ) throws -> LiveStackFinishedSnapshot {
        guard let pointer = handle else { throw LiveStackSessionError.closed }
        let protectedSources = try LiveStackNativeSession.decodeState(pointer).protectedSources
        return try withoutActuallyEscaping(progress) { handler in
            let sink = Unmanaged.passRetained(ReintegrateProgressSink(handler: handler))
            defer { sink.release() }
            var error: UnsafeMutablePointer<CChar>?
            let snapshot = directory.withCString {
                seiza_live_stacker_finish_reintegration(&handle, Float(lowSigma), Float(highSigma),
                    $0, cancel?.pointer, reintegrateProgressCallback, sink.toOpaque(), &error)
            }
            guard let snapshot else {
                throw LiveStackSessionError.core(
                    CalibrationService.takeOwnedError(&error, fallback: "Could not match mosaic backgrounds."))
            }
            CalibrationService.discardError(&error)
            return LiveStackFinishedSnapshot(pointer: snapshot, protectedSources: protectedSources)
        }
    }

    /// Integrates every admitted frame again with leave-one-out rejection
    /// and returns a new snapshot. The live stacker is not changed. Sigma
    /// values of zero or less take the core's default.
    static func run(
        _ handle: OpaquePointer,
        lowSigma: Double,
        highSigma: Double,
        cancel: CalibrationCancelSignal?,
        progress: (LiveStackReintegrationProgress) -> Void
    ) throws -> LiveStackFinishedSnapshot {
        let protectedSources = try LiveStackNativeSession.decodeState(handle).protectedSources
        return try withoutActuallyEscaping(progress) { handler in
            let sink = Unmanaged.passRetained(ReintegrateProgressSink(handler: handler))
            defer { sink.release() }
            var errorPointer: UnsafeMutablePointer<CChar>?
            let snapshot = seiza_live_stacker_reintegrate(
                handle,
                Float(lowSigma.isFinite ? lowSigma : 0),
                Float(highSigma.isFinite ? highSigma : 0),
                cancel?.pointer,
                reintegrateProgressCallback,
                sink.toOpaque(),
                &errorPointer)
            guard let snapshot else {
                throw LiveStackSessionError.core(
                    CalibrationService.takeOwnedError(&errorPointer, fallback:
                        "The Seiza core could not remove transients from the stack."))
            }
            CalibrationService.discardError(&errorPointer)
            return LiveStackFinishedSnapshot(pointer: snapshot, protectedSources: protectedSources)
        }
    }
}

/// Atomic FITS publication. The native writer targets a staging file in a
/// same-volume item-replacement directory — never beside the destination,
/// where a sandboxed save-panel grant covers only the exact chosen path —
/// and the finished file is swapped into place with the sandbox-sanctioned
/// atomic replace.
enum LiveStackAtomicFITS {
    static let stagingPrefix = ".seiza-stack-"

    static func write(
        to path: String,
        using writer: (String, inout UnsafeMutablePointer<CChar>?) -> Bool
    ) throws {
        let destination = URL(fileURLWithPath: path)
        let stagingDirectory = (try? FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: destination,
            create: true))
            ?? FileManager.default.temporaryDirectory
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let staging = stagingDirectory
            .appendingPathComponent("\(stagingPrefix)\(token).fits")
        defer {
            try? FileManager.default.removeItem(at: staging)
            if stagingDirectory != FileManager.default.temporaryDirectory {
                try? FileManager.default.removeItem(at: stagingDirectory)
            }
        }
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard writer(staging.path, &errorPointer) else {
            throw LiveStackSessionError.core(
                CalibrationService.takeOwnedError(&errorPointer, fallback:
                    "The Seiza core could not write the stack output."))
        }
        CalibrationService.discardError(&errorPointer)
        do {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
        } catch {
            // A cross-volume staging directory cannot be swapped. Stream the
            // finished bytes into the granted path in place: the previous
            // output is never unlinked first, and a write-only grant that
            // forbids create/delete still works.
            if !FileManager.default.fileExists(atPath: destination.path) {
                FileManager.default.createFile(atPath: destination.path, contents: nil)
            }
            let input = try FileHandle(forReadingFrom: staging)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            try output.truncate(atOffset: 0)
            while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
            try output.synchronize()
        }
    }
}

/// Owns one native live stacker. Every call runs serialized inside the
/// actor; borrowed native buffers are copied before they escape. Native
/// calls are not cancellable — cancellation is observed between calls.
actor LiveStackNativeSession {
    /// Native calls block for seconds at a time; a dedicated serial queue
    /// keeps them off the cooperative pool while preserving actor
    /// serialization.
    private let queue = DispatchSerialQueue(label: "fyi.seiza.mac.live-stacker")

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    private var stacker: OpaquePointer?
    private var finalized = false

    nonisolated let channelReferencePath: String?
    nonisolated let referenceSelection: StackChannelReferenceSelection?

    private init(stacker: OpaquePointer, channelReferencePath: String? = nil,
                 referenceSelection: StackChannelReferenceSelection? = nil) {
        self.stacker = stacker
        self.channelReferencePath = channelReferencePath
        self.referenceSelection = referenceSelection
    }

    /// Opens a new stacker on a reference light, with optional masters.
    static func open(
        referencePath: String,
        optionsJSON: String,
        calibration: ImageStackCalibration,
        referenceImagePath: String? = nil,
        candidatePaths: [String] = []
    ) throws -> LiveStackNativeSession {
        let opened = try StackNativeOpener.open(
            candidates: candidatePaths.isEmpty ? [referencePath] : candidatePaths,
            referenceImagePath: referenceImagePath, optionsJSON: optionsJSON, calibration: calibration)
        return LiveStackNativeSession(stacker: opened.handle,
            channelReferencePath: opened.selection?.channelReferencePath ?? referencePath,
            referenceSelection: opened.selection)
    }

    /// Reopens a saved checkpoint context. The restored stacker retains its
    /// registration reference, calibration, rejection state, and ledger.
    static func resume(contextPath: String, gpuJSON: String? = nil) throws -> LiveStackNativeSession {
        var errorPointer: UnsafeMutablePointer<CChar>?
        let handle = contextPath.withCString { path in
            if let gpuJSON {
                return gpuJSON.withCString { seiza_live_stacker_open_context_with_gpu(path, $0, &errorPointer) }
            }
            return seiza_live_stacker_open_context(path, &errorPointer)
        }
        guard let handle else {
            throw LiveStackSessionError.core(
                CalibrationService.takeOwnedError(&errorPointer, fallback:
                    "The Seiza core could not reopen the live-stack checkpoint."))
        }
        return LiveStackNativeSession(stacker: handle)
    }

    var isFinalized: Bool { finalized }

    func push(path: String) throws -> LiveStackPushOutcome {
        let handle = try requireHandle()
        let acceptedBefore = seiza_live_stacker_accepted_frames(handle)
        var errorPointer: UnsafeMutablePointer<CChar>?
        let response = path.withCString { pointer in
            seiza_live_stacker_push_fits_json(handle, pointer, &errorPointer)
        }
        guard let response else {
            return LiveStackPushOutcome(
                disposition: nil,
                nativeError: CalibrationService.takeOwnedError(
                    &errorPointer, fallback: "The frame could not be read."))
        }
        defer { seiza_string_free(response) }
        CalibrationService.discardError(&errorPointer)
        let data = Data(bytes: response, count: strlen(response))
        if let disposition = try? JSONDecoder().decode(
            ImageStackDisposition.self, from: data) {
            return LiveStackPushOutcome(disposition: disposition, nativeError: nil)
        }
        // The accumulator has already committed this frame; an undecodable
        // disposition must not lose the outcome, so derive it from the
        // native counters instead of failing.
        let accepted = seiza_live_stacker_accepted_frames(handle) > acceptedBefore
        return LiveStackPushOutcome(
            disposition: ImageStackDisposition(
                source: path,
                accepted: accepted,
                reason: accepted
                    ? nil
                    : "The Seiza core returned an unreadable disposition."),
            nativeError: nil)
    }

    func counts() throws -> LiveStackSessionCounts {
        let handle = try requireHandle()
        return LiveStackSessionCounts(
            acceptedFrames: Int(seiza_live_stacker_accepted_frames(handle)),
            rejectedFrames: Int(seiza_live_stacker_rejected_frames(handle)))
    }

    func state() throws -> LiveStackNativeState {
        let handle = try requireHandle()
        return try readState(handle)
    }

    /// Saves the opaque context and returns the state describing it, in one
    /// serialized step so the state can never describe a later accumulator
    /// than the file.
    func saveContext(to contextPath: String) throws -> LiveStackNativeState {
        let handle = try requireHandle()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let saved = contextPath.withCString { path in
            seiza_live_stacker_save_context(handle, path, &errorPointer)
        }
        guard saved else {
            throw LiveStackSessionError.core(
                CalibrationService.takeOwnedError(&errorPointer, fallback:
                    "The Seiza core could not save the live-stack checkpoint."))
        }
        CalibrationService.discardError(&errorPointer)
        return try readState(handle)
    }

    /// Atomically replaces the active masters. The complete set is validated
    /// for geometry/layout before anything changes; each pushed light is then
    /// checked against the active masters' sensor and optical metadata. A
    /// failed replacement leaves the stacker untouched.
    func setCalibration(_ calibration: ImageStackCalibration) throws {
        let handle = try requireHandle()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let succeeded = withOptionalCString(calibration.bias?.path) { bias in
            withOptionalCString(calibration.dark?.path) { dark in
                withOptionalCString(calibration.flat?.path) { flat in
                    seiza_live_stacker_set_calibration_fits(
                        handle,
                        bias,
                        dark,
                        flat,
                        calibration.overridesDarkExposure
                            ? calibration.darkExposureSeconds
                            : 0,
                        &errorPointer)
                }
            }
        }
        guard succeeded else {
            throw LiveStackSessionError.core(
                CalibrationService.takeOwnedError(&errorPointer, fallback:
                    "The Seiza core could not apply the calibration masters."))
        }
        CalibrationService.discardError(&errorPointer)
    }

    func renderPreview(
        configJSON: String,
        maxDimension: UInt32
    ) throws -> LiveStackPreview {
        let handle = try requireHandle()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let image = configJSON.withCString { config in
            seiza_live_stacker_render_preview(
                handle, config, maxDimension, &errorPointer)
        }
        guard let image else {
            throw LiveStackSessionError.core(
                CalibrationService.takeOwnedError(&errorPointer, fallback:
                    "The Seiza core could not render the live preview."))
        }
        defer { seiza_rendered_image_free(image) }
        CalibrationService.discardError(&errorPointer)
        let width = Int(seiza_rendered_image_width(image))
        let height = Int(seiza_rendered_image_height(image))
        let length = Int(seiza_rendered_image_rgba_length(image))
        guard width > 0, height > 0, length == width * height * 4,
            let rgba = seiza_rendered_image_rgba(image)
        else {
            throw LiveStackSessionError.invalidState(
                "The Seiza core returned an invalid live preview.")
        }
        return LiveStackPreview(
            rgba: Data(bytes: rgba, count: length),
            width: width,
            height: height)
    }

    /// Captures a lightweight export snapshot; ingestion may continue while
    /// the returned snapshot is written on another thread.
    func exportSnapshot() throws -> LiveStackExportSnapshot {
        let handle = try requireHandle()
        let accepted = Int(seiza_live_stacker_accepted_frames(handle))
        let protectedSources = try readState(handle).protectedSources
        var errorPointer: UnsafeMutablePointer<CChar>?
        let snapshot = seiza_live_stacker_export_snapshot(handle, &errorPointer)
        guard let snapshot else {
            throw LiveStackSessionError.core(
                CalibrationService.takeOwnedError(&errorPointer, fallback:
                    "The Seiza core could not snapshot the live stack."))
        }
        CalibrationService.discardError(&errorPointer)
        return LiveStackExportSnapshot(pointer: snapshot, acceptedFrames: accepted, protectedSources: protectedSources)
    }

    /// Measures the accumulator's noise at the current depth. Nil means no
    /// reading is available yet — an ordinary early-stack answer.
    func measureDepth() throws -> StackSnrSample? {
        let handle = try requireHandle()
        var sample = SeizaSnrSample()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let result = seiza_live_stacker_measure_depth(handle, &sample, &errorPointer)
        switch result {
        case 1:
            CalibrationService.discardError(&errorPointer)
            return StackSnrSample(native: sample)
        case 0:
            guard errorPointer == nil else {
                throw LiveStackSessionError.core(
                    CalibrationService.takeOwnedError(&errorPointer, fallback:
                        "The Seiza core could not measure the stack depth."))
            }
            return nil
        default:
            throw LiveStackSessionError.core(
                CalibrationService.takeOwnedError(&errorPointer, fallback:
                    "The Seiza core could not measure the stack depth."))
        }
    }

    /// Integrates every admitted frame again from its source file with
    /// leave-one-out rejection and returns the result as a separate
    /// snapshot. The live stacker is unchanged, so this must run before
    /// `finish()`. Progress is reported on the session's queue.
    func reintegrate(
        lowSigma: Double,
        highSigma: Double,
        cancel: CalibrationCancelSignal? = nil,
        progress: @Sendable (LiveStackReintegrationProgress) -> Void = { _ in }
    ) throws -> LiveStackFinishedSnapshot {
        let handle = try requireHandle()
        return try LiveStackReintegration.run(
            handle,
            lowSigma: lowSigma,
            highSigma: highSigma,
            cancel: cancel,
            progress: progress)
    }

    /// Consumes the stacker and returns the finished snapshot. After this
    /// call the session cannot push or checkpoint again.
    func finish() throws -> LiveStackFinishedSnapshot {
        let handle = try requireHandle()
        let protectedSources = try readState(handle).protectedSources
        var errorPointer: UnsafeMutablePointer<CChar>?
        finalized = true
        let snapshot = seiza_live_stacker_finish(&stacker, &errorPointer)
        stacker = nil
        guard let snapshot else {
            throw LiveStackSessionError.core(
                CalibrationService.takeOwnedError(&errorPointer, fallback:
                    "The Seiza core could not finish the live stack."))
        }
        CalibrationService.discardError(&errorPointer)
        return LiveStackFinishedSnapshot(pointer: snapshot, protectedSources: protectedSources)
    }

    func close() {
        if let stacker {
            seiza_live_stacker_free(stacker)
        }
        stacker = nil
    }

    private func requireHandle() throws -> OpaquePointer {
        guard let stacker else { throw LiveStackSessionError.closed }
        return stacker
    }

    private func readState(_ handle: OpaquePointer) throws -> LiveStackNativeState {
        try Self.decodeState(handle)
    }

    fileprivate static func decodeState(
        _ handle: OpaquePointer
    ) throws -> LiveStackNativeState {
        var errorPointer: UnsafeMutablePointer<CChar>?
        let response = seiza_live_stacker_state_json(handle, &errorPointer)
        guard let response else {
            throw LiveStackSessionError.core(
                CalibrationService.takeOwnedError(&errorPointer, fallback:
                    "The Seiza core could not report the live-stack state."))
        }
        defer { seiza_string_free(response) }
        CalibrationService.discardError(&errorPointer)
        let data = Data(bytes: response, count: strlen(response))
        let state = try JSONDecoder().decode(LiveStackNativeState.self, from: data)
        guard state.isValidFromCore else {
            throw LiveStackSessionError.invalidState(
                "The Seiza core returned invalid live-stack state.")
        }
        return state
    }
}

func withOptionalCString<Result>(
    _ value: String?,
    _ body: (UnsafePointer<CChar>?) -> Result
) -> Result {
    guard let value else { return body(nil) }
    return value.withCString(body)
}
