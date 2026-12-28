import Foundation

/// How many planned lights the mosaic planner could not place.
struct MosaicShortfall: Equatable, Sendable {
    let unplaced: Int
    let total: Int

    /// More than a tenth left out means the anchor, not a few stray lights, is
    /// the likely cause. A stray pointing or cloud costs a light or two, which
    /// is only a large share when it is over a third of a tiny set.
    var isExcessive: Bool {
        total > 0 && ((unplaced >= 3 && unplaced * 10 > total) || unplaced * 3 > total)
    }

    /// Compares the unplaced shares.
    func isSmaller(than other: Self) -> Bool { unplaced * other.total < other.unplaced * total }

    /// Places at least a tenth more of the lights. Two equivalent anchors can
    /// differ by a marginal light, which is no reason to replace the default.
    func isClearlyBetter(than other: Self) -> Bool {
        (other.unplaced * total - unplaced * other.total) * 10 >= total * other.total
    }

    /// Reads the planner's count of lights that joined no panel. The core
    /// reports it only as a sentence; a planner that places every light writes none.
    static func read(_ notes: [String], plannedLights: Int) -> Self {
        for note in notes {
            guard let end = note.range(of: " lights did not join the canvas")?.lowerBound else { continue }
            let words = note[..<end].split(separator: " ", omittingEmptySubsequences: false)
            if words.count == 3, words[1] == "of", let unplaced = Int(words[0]), let total = Int(words[2]),
                unplaced >= 0, total > 0, unplaced <= total {
                return Self(unplaced: unplaced, total: total)
            }
        }
        return Self(unplaced: 0, total: plannedLights)
    }
}

/// A planned, still empty native stack. It frees the handle unless taken.
protocol MosaicPlan: AnyObject {
    func close()
}

final class PlannedMosaic: MosaicPlan {
    private var handle: OpaquePointer?
    let note: String
    let planningNotes: [String]
    /// On a shared canvas, how many of this stack's own lights could not be
    /// registered or matched in brightness and will be rejected when pushed.
    let unplacedOnSharedCanvas: Int
    /// The core hands its notes on to a stack opened on this one's canvas.
    let nativeNoteCount: Int
    let sensorRegions: [MosaicResidualCell?]?

    init(handle: OpaquePointer, note: String, planningNotes: [String], unplacedOnSharedCanvas: Int,
         nativeNoteCount: Int, sensorRegions: [MosaicResidualCell?]?) {
        self.handle = handle
        self.note = note
        self.planningNotes = planningNotes
        self.unplacedOnSharedCanvas = unplacedOnSharedCanvas
        self.nativeNoteCount = nativeNoteCount
        self.sensorRegions = sensorRegions
    }

    deinit { close() }

    func close() {
        if let handle { seiza_live_stacker_free(handle) }
        handle = nil
    }

    /// Moves the native stack to the caller, who must free or finish it.
    func take() throws -> OpaquePointer {
        guard let taken = handle else { throw ImageStackError.core("The mosaic plan was already used.") }
        handle = nil
        return taken
    }

    /// The canvas for another filter to start on, while this plan is open.
    func canvas() throws -> MosaicCanvasSource {
        guard let handle else { throw ImageStackError.core("The mosaic plan was already used.") }
        return MosaicCanvasSource(handle: handle, nativeNoteCount: nativeNoteCount)
    }
}

/// A live expanded stack whose grid another filter borrows. Never owns it.
struct MosaicCanvasSource {
    let handle: OpaquePointer
    let nativeNoteCount: Int
}

/// One filter's lights and masters on a shared canvas. Matches the core's
/// CanvasChannel: camelCase, unknown fields refused.
struct MosaicCanvasChannel: Encodable {
    let paths: [String]
    let bias: String?
    let dark: String?
    let flat: String?
    let darkExposureSeconds: Double?

    init(paths: [String], calibration: ImageStackCalibration) {
        self.paths = paths
        bias = calibration.bias?.path
        dark = calibration.dark?.path
        flat = calibration.flat?.path
        darkExposureSeconds = calibration.overridesDarkExposure ? calibration.darkExposureSeconds : nil
    }
}

/// Native options for one stack, with any learned sensor defects.
struct PreparedMosaicOptions {
    let json: String
    let defectNote: String?
}

/// A planned stack with the light order and options that planned it.
struct MosaicOpening {
    let plan: PlannedMosaic
    /// Starts with the light that anchors the stack.
    let inputs: [URL]
    let options: PreparedMosaicOptions
    /// What the person should know about the anchor, or nil.
    var anchorNote: String?
}

/// Chooses the light that anchors an expanded mosaic. The native planner is
/// the only judge: an anchor whose camera angle or pointing cannot be matched
/// across the narrow overlap with the next panel leaves that panel, and every
/// panel reachable only through it, off the canvas.
enum MosaicAnchor {
    // Planning reads every light. On a large mosaic a poor anchor is cheaper
    // to find on a sample. Below three times the sample, planning in full is
    // cheap enough that a good default should not be planned twice.
    static let probeLights = 32
    static let probeThreshold = 3 * probeLights
    static let minimumProbeLightsPerFilter = 4
    static let maximumCandidates = 4

    /// Evenly spaced lights, always including the first and the last.
    static func sample(_ ordered: [URL], count: Int) -> [URL] {
        guard count >= 2, ordered.count > count else { return ordered }
        return (0..<count).map { ordered[$0 * (ordered.count - 1) / (count - 1)] }
    }

    /// The default anchor, then lights from the middle and quarters of the
    /// capture-time order. A rig is usually rebuilt between seasons, not
    /// within one, so the bulk of a long project shares one camera angle even
    /// when its newest night does not.
    static func candidates(_ ordered: [URL]) -> [URL] {
        let count = ordered.count
        var result: [URL] = []
        for index in [0, count / 2, count / 4, count * 3 / 4] where index < count {
            if !result.contains(ordered[index]) { result.append(ordered[index]) }
        }
        return Array(result.prefix(maximumCandidates))
    }

    static func starting(with first: URL, _ urls: [URL]) -> [URL] {
        [first] + urls.filter { $0 != first }
    }

    /// Only these failures say that the anchor is at fault: nothing joins it,
    /// or it has too few stars or no measurable noise. The same light in any
    /// other place is merely left out.
    static func isAnchorFailure(_ message: String) -> Bool {
        [
            "could not join the overlapping mosaic",
            "anchor could not join the shared canvas",
            "reference frame has only",
            "reference stars do not form a usable nondegenerate triangle",
            "frame weighting needs a reference frame whose noise can be measured",
        ].contains { message.contains($0) }
    }

    /// The canvas grows with the panels an anchor connects, so one anchor can
    /// exceed the limit where another, which connects less, does not.
    static func isCanvasLimitFailure(_ message: String) -> Bool {
        message.contains("exceeds the limit of") || message.contains("exceed the expanded-canvas limit of")
    }

    /// Failures that only combining the filters can cause.
    static func preventsSharing(_ message: String) -> Bool {
        isAnchorFailure(message) || isCanvasLimitFailure(message)
            || message.contains("has a different channel count")
    }

    /// The plan that was kept, and what the default did when it was passed over.
    struct Choice<Plan: MosaicPlan> {
        let plan: Plan
        let winner: Int
        var original = MosaicShortfall(unplaced: 0, total: 0)
        var originalFailure: String?
        /// The default was passed over on a sample, not on all lights.
        var onSample = false
        /// Another anchor needed more canvas than the limit allows.
        var limitFailure: String?
    }

    /// One plan's outcome. A plan that failed has no plan object.
    private struct Trial<Plan: MosaicPlan> {
        let plan: Plan?
        let shortfall: MosaicShortfall
        let failure: String?
        let placedLights: Bool

        /// Good enough to replace the default, which had its own outcome.
        func replaces(_ original: Self) -> Bool {
            placedLights && (!original.placedLights || shortfall.isClearlyBetter(than: original.shortfall))
        }

        /// Only the count outlives a rejected plan.
        func closed() -> Self {
            plan?.close()
            return Self(plan: nil, shortfall: shortfall, failure: failure, placedLights: placedLights)
        }
    }

    /// Plans with each candidate anchor until one places the lights, and
    /// returns that candidate's full plan.
    ///
    /// A sample can clear an anchor but not condemn them all: it may simply
    /// miss the lights that bridge two panels. When no candidate places the
    /// sample, the default is planned in full, and if it falls short there, so
    /// is the best of the others.
    ///
    /// - Parameters:
    ///   - count: How many candidates there are, default first.
    ///   - sampled: Try candidates on a sample before planning in full.
    ///   - limitIsFatal: Throw when another anchor exceeds the canvas limit,
    ///     instead of keeping a default that connects less.
    ///   - open: Plans with a candidate, on the sample (true) or in full.
    ///   - judge: How many of that plan's lights it left out.
    ///   - plannedLights: How many lights that plan covers.
    static func choose<Plan: MosaicPlan>(
        count: Int, sampled: Bool, limitIsFatal: Bool,
        open: (Int, Bool) throws -> Plan,
        judge: (Plan, Int) -> MosaicShortfall,
        plannedLights: (Int, Bool) -> Int,
        report: (String) -> Void
    ) throws -> Choice<Plan> {
        var limit: String?
        func openInFull(_ candidate: Int) throws -> Plan {
            report(candidate == 0 ? "Planning expanded mosaic canvas…"
                : "Planning with mosaic anchor \(candidate + 1) of \(count)…")
            return try open(candidate, false)
        }
        func attempt(_ candidate: Int, sample: Bool) throws -> Trial<Plan> {
            let lights = plannedLights(candidate, sample)
            do {
                let plan: Plan
                if sample {
                    report("Checking mosaic anchor \(candidate + 1) of \(count) on a sample of lights…")
                    plan = try open(candidate, true)
                } else {
                    plan = try openInFull(candidate)
                }
                return Trial(plan: plan, shortfall: judge(plan, lights), failure: nil, placedLights: true)
            } catch ImageStackError.core(let message) where isAnchorFailure(message)
                || (candidate != 0 && !limitIsFatal && isCanvasLimitFailure(message)) {
                if isCanvasLimitFailure(message), limit == nil { limit = message }
                return Trial(plan: nil, shortfall: MosaicShortfall(unplaced: max(1, lights - 1), total: lights),
                             failure: message, placedLights: false)
            }
        }
        func replacement(_ plan: Plan, _ winner: Int, _ original: Trial<Plan>, onSample: Bool) -> Choice<Plan> {
            Choice(plan: plan, winner: winner, original: original.shortfall,
                   originalFailure: original.failure, onSample: onSample)
        }
        // The limit is what the person can act on.
        func keepingDefault(_ plan: Plan) -> Choice<Plan> { Choice(plan: plan, winner: 0, limitFailure: limit) }

        if count == 1 { return keepingDefault(try openInFull(0)) }

        var trials: [Int: Trial<Plan>] = [:]
        for candidate in 0..<count {
            let trial = try attempt(candidate, sample: sampled)
            let good = trial.placedLights && !trial.shortfall.isExcessive
                && (candidate == 0 || trial.replaces(trials[0]!))
            if good, !sampled, let plan = trial.plan {
                return candidate == 0 ? keepingDefault(plan)
                    : replacement(plan, candidate, trials[0]!, onSample: false)
            }
            // One canvas at a time.
            trials[candidate] = trial.closed()
            guard good else { continue }
            if candidate == 0 { return keepingDefault(try openInFull(0)) }
            let full = try attempt(candidate, sample: false)
            if let plan = full.plan { return replacement(plan, candidate, trials[0]!, onSample: true) }
            trials[candidate] = full
            break
        }

        // No candidate placed nearly everything. Another anchor has to be
        // clearly better than the default to replace it.
        func rank(_ candidate: Int) -> Int {
            guard let trial = trials[candidate] else { return 1 } // Not tried yet.
            guard let failure = trial.failure else { return 0 }
            return isCanvasLimitFailure(failure) ? 3 : 2
        }
        var best = 1
        for candidate in 1..<count where candidate != best {
            if rank(candidate) < rank(best) {
                best = candidate
            } else if rank(candidate) == rank(best), let trial = trials[candidate], let leader = trials[best],
                trial.shortfall.isSmaller(than: leader.shortfall) {
                best = candidate
            }
        }
        let first = trials[0]!
        if !sampled {
            if let trial = trials[best], trial.replaces(first) {
                return replacement(try openInFull(best), best, first, onSample: false)
            }
            if let failure = first.failure { throw ImageStackError.core(limit ?? failure) }
            return keepingDefault(try openInFull(0))
        }

        var original = try attempt(0, sample: false)
        if let plan = original.plan, !original.shortfall.isExcessive { return keepingDefault(plan) }
        original = original.closed()
        if trials[best]?.failure.map(isCanvasLimitFailure) != true {
            let other = try attempt(best, sample: false)
            if other.replaces(original), let plan = other.plan {
                return replacement(plan, best, original, onSample: false)
            }
            _ = other.closed()
        }
        if let failure = original.failure { throw ImageStackError.core(limit ?? failure) }
        return keepingDefault(try openInFull(0))
    }

    /// What to say about a replaced geometry anchor, or one that a larger canvas might replace.
    static func note<Plan>(_ choice: Choice<Plan>, names: [String]) -> String? {
        if choice.winner == 0 {
            return choice.limitFailure.map {
                "Another anchor than \(names[0]) needs a larger canvas (\(sentence($0))). "
                    + "Raise the canvas limit under Registration and Canvas Limits to try it."
            }
        }
        return (choice.onSample ? "On a sample of \(choice.original.total) lights, anchoring" : "Anchoring")
            + " the mosaic on \(names[0]) "
            + (choice.originalFailure.map { "connected no other light (\(sentence($0)))" }
                ?? "left \(choice.original.unplaced) of \(choice.original.total) lights off the canvas")
            + ", so the canvas is anchored on \(names[choice.winner]) instead."
    }

    /// Says so when a large share of a mosaic's lights was left out, with the
    /// most common reason. Small losses stay in the counts.
    static func rejectionWarning(_ dispositions: [ImageStackDisposition], rejected: Int, total: Int,
                                 pinnedReference: Bool) -> String? {
        guard MosaicShortfall(unplaced: rejected, total: total).isExcessive else { return nil }
        var counts: [(reason: String, count: Int)] = []
        for item in dispositions where !item.accepted {
            guard let reason = item.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { continue }
            if let index = counts.firstIndex(where: { $0.reason == reason }) { counts[index].count += 1 }
            else { counts.append((reason, 1)) }
        }
        var text = "\(rejected) of \(total) lights were not stacked."
        // The first of equally common reasons, as they were met.
        if let most = counts.reversed().max(by: { $0.count < $1.count }) {
            text += " Most common reason (\(most.count) \(most.count == 1 ? "light" : "lights")): \(sentence(most.reason))."
        }
        if pinnedReference {
            text += " The chosen mosaic reference may not connect to the other panels. "
                + "Try the default reference, or a light from the middle of the mosaic."
        }
        return text
    }

    static func join(_ notes: String?...) -> String? {
        let joined = notes.compactMap { $0 }.joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }

    /// A message without its closing full stop, to go inside a sentence.
    static func sentence(_ message: String) -> String {
        var text = Substring(message)
        while text.hasSuffix(".") { text.removeLast() }
        return String(text)
    }

    /// A reference the person picked is kept; its shortfall is reported instead.
    static func isPinned(_ request: ImageStackRequest) -> Bool {
        request.mosaicReference != nil && !request.choosesReferenceAutomatically
    }

    /// The default light order, starting with the picked, scored or default anchor.
    static func order(_ request: ImageStackRequest, cancellation: ImageStackCancellation,
                      report: (String) -> Void) throws -> [URL] {
        report(request.inputsArePrestacked ? "Ordering mosaic panels…" : "Ordering mosaic lights by capture time…")
        let ordered = try StackReferenceSelector.mosaicOrder(request.inputs,
            centeringSolvedPanels: request.inputsArePrestacked && request.mosaicReference == nil
                && !request.choosesReferenceAutomatically)
        if cancellation.isCancelled { throw CancellationError() }
        var anchor = request.mosaicReference ?? ordered[0]
        if request.choosesReferenceAutomatically {
            report("Scoring \(request.inputs.count) channel reference candidates…")
            anchor = ordered[try StackReferenceSelector.choose(ordered).referenceIndex]
            if cancellation.isCancelled { throw CancellationError() }
        }
        guard ordered.contains(anchor) else {
            throw ImageStackError.invalidRequest("Choose a mosaic reference from the selected lights.")
        }
        return starting(with: anchor, ordered)
    }

    static func prepareOptions(_ request: ImageStackRequest, inputs: [URL],
                               cancellation: ImageStackCancellation, report: (String) -> Void) throws -> PreparedMosaicOptions {
        guard request.canLearnMosaicDefects else {
            return PreparedMosaicOptions(json: String(decoding: try request.options.jsonData, as: UTF8.self), defectNote: nil)
        }
        report("Learning sensor defects from dithered lights…")
        let learned = try StackNativeOpener.learnMosaicDefects(paths: inputs.map(\.path),
            options: request.options, calibration: request.calibration, cancellation: cancellation)
        return PreparedMosaicOptions(json: learned.optionsJSON, defectNote: learned.note)
    }

    /// Plans one stack's own canvas, replacing an anchor that cannot connect it.
    static func openOwnCanvas(_ request: ImageStackRequest, cancellation: ImageStackCancellation,
                              report: (String) -> Void) throws -> MosaicOpening {
        let inputs = try order(request, cancellation: cancellation, report: report)
        let options = try prepareOptions(request, inputs: inputs, cancellation: cancellation, report: report)
        // A picked reference stays. Preintegrated panels are already ordered
        // around a central one and are too few to sample.
        let anchors = isPinned(request) || request.inputsArePrestacked ? [inputs[0]] : candidates(inputs)
        // Every candidate is judged on the same lights.
        let probe = sample(inputs, count: probeLights)
        func lights(_ candidate: Int, _ sample: Bool) -> [URL] {
            starting(with: anchors[candidate], sample ? probe : inputs)
        }
        let choice: Choice<PlannedMosaic> = try choose(
            count: anchors.count, sampled: inputs.count > probeThreshold, limitIsFatal: false,
            open: { candidate, sample in
                try StackNativeOpener.openExpanded(paths: lights(candidate, sample).map(\.path),
                    optionsJSON: options.json, calibration: request.calibration,
                    maximumMegasamples: request.options.maximumCanvasMegasamples,
                    cancellation: cancellation, libraryPlan: request.libraryPlan)
            },
            judge: { plan, count in MosaicShortfall.read(plan.planningNotes, plannedLights: count) },
            plannedLights: { candidate, sample in lights(candidate, sample).count },
            report: report)
        return MosaicOpening(plan: choice.plan, inputs: starting(with: anchors[choice.winner], inputs),
            options: options, anchorNote: note(choice, names: anchors.map(\.lastPathComponent)))
    }
}

/// The expanded stacks of one batch that share a canvas. The union of all
/// their lights is planned once; each filter is then started on that grid from
/// the stack before it, which is still open when it hands over.
final class SharedMosaicCanvas {
    private let batchIndices: [Int]
    private let jobs: [ImageStackJob]
    private let cancellation: ImageStackCancellation
    private var inputs: [[URL]]
    private var options: [Int: PreparedMosaicOptions] = [:]
    private var remaining: [Int] = []
    private var separate: [Int: String] = [:]
    private var placed: Set<Int> = []
    private var geometryAnchor = ""
    private var ready: (job: Int, opening: Result<MosaicOpening, Error>)?
    private(set) var isPlanned = false

    private init(batchIndices: [Int], jobs: [ImageStackJob], cancellation: ImageStackCancellation) {
        self.batchIndices = batchIndices
        self.jobs = batchIndices.map { jobs[$0] }
        self.cancellation = cancellation
        inputs = self.jobs.map(\.request.inputs)
    }

    /// Maps each batch index to its shared canvas, when it has one.
    static func group(_ jobs: [ImageStackJob], cancellation: ImageStackCancellation) -> [Int: SharedMosaicCanvas] {
        var members: [String: [Int]] = [:]
        for (index, job) in jobs.enumerated() {
            if let key = job.request.sharedCanvasKey { members[key, default: []].append(index) }
        }
        var canvases: [Int: SharedMosaicCanvas] = [:]
        // One output has nothing to share a canvas with.
        for indices in members.values where indices.count > 1 {
            let canvas = SharedMosaicCanvas(batchIndices: indices, jobs: jobs, cancellation: cancellation)
            for index in indices { canvases[index] = canvas }
        }
        return canvases
    }

    /// The batch index of the stack that is planned, or failed to plan, and runs next.
    var nextJob: Int? { ready.map { batchIndices[$0.job] } }
    var lightCount: Int { inputs.reduce(0) { $0 + $1.count } }

    /// Why a stack of this group is planned on its own canvas after all.
    func separateReason(_ batchIndex: Int) -> String? {
        batchIndices.firstIndex(of: batchIndex).flatMap { separate[$0] }
    }

    /// Which outputs really share the canvas. Known only after the batch: a
    /// filter can turn out not to fit after others are written.
    func sharedNote(_ batchIndex: Int) -> String? {
        guard let job = batchIndices.firstIndex(of: batchIndex), placed.contains(job) else { return nil }
        guard placed.count > 1 else { return "The canvas geometry is anchored on \(geometryAnchor)." }
        let titles = placed.sorted().map { jobs[$0].group.title }.joined(separator: ", ")
        return "One canvas shared by \(titles), with its geometry anchored on \(geometryAnchor)."
    }

    /// Hands the ready stack to its caller.
    func take() throws -> MosaicOpening {
        guard let next = ready else { throw ImageStackError.core("No stack is ready on the shared mosaic canvas.") }
        ready = nil
        let opening = try next.opening.get()
        placed.insert(next.job)
        return opening
    }

    func close() {
        if case .success(let opening)? = ready?.opening { opening.plan.close() }
        ready = nil
    }

    private func preparedOptions(_ job: Int, report: (String) -> Void) throws -> PreparedMosaicOptions {
        if let existing = options[job] { return existing }
        let title = jobs[job].group.title
        let prepared = try MosaicAnchor.prepareOptions(jobs[job].request, inputs: inputs[job],
            cancellation: cancellation) { report("\(title): \($0)") }
        options[job] = prepared
        return prepared
    }

    // The anchoring filter leads, so its first light anchors the union.
    private func channels(anchorJob: Int, anchor: URL, sample: Bool) -> [MosaicCanvasChannel] {
        let total = lightCount
        return ([anchorJob] + jobs.indices.filter { $0 != anchorJob }).map { job in
            var lights = inputs[job]
            // Sample before the anchor moves to the front, so every candidate
            // is judged on the same lights.
            if sample {
                lights = MosaicAnchor.sample(lights, count: max(MosaicAnchor.minimumProbeLightsPerFilter,
                    MosaicAnchor.probeLights * lights.count / total))
            }
            if job == anchorJob { lights = MosaicAnchor.starting(with: anchor, lights) }
            return MosaicCanvasChannel(paths: lights.map(\.path), calibration: jobs[job].request.calibration)
        }
    }

    /// Plans the union and readies the stack whose light anchors it.
    func plan(report: (String) -> Void) throws {
        isPlanned = true
        for job in jobs.indices {
            let title = jobs[job].group.title
            inputs[job] = try MosaicAnchor.order(jobs[job].request, cancellation: cancellation) { report("\(title): \($0)") }
        }

        // Each filter's own first light can anchor the geometry without
        // changing any filter's brightness reference. Only then is one
        // filter's reference replaced. References the person picked are the
        // only candidates when there are any.
        let pinned = jobs.contains { MosaicAnchor.isPinned($0.request) }
        var candidates = jobs.indices.filter { !pinned || MosaicAnchor.isPinned(jobs[$0].request) }
            .prefix(MosaicAnchor.maximumCandidates - 1).map { (job: $0, url: inputs[$0][0]) }
        if !pinned, let job = jobs.indices.first(where: { !jobs[$0].request.inputsArePrestacked && inputs[$0].count >= 3 }) {
            let middle = inputs[job][inputs[job].count / 2]
            if !candidates.contains(where: { $0.url == middle }) { candidates.append((job, middle)) }
        }

        // Each preintegrated panel may be the only image of its position, so a
        // sample of them would fall apart.
        let sampled = lightCount > MosaicAnchor.probeThreshold && !jobs.contains { $0.request.inputsArePrestacked }
        let choice: MosaicAnchor.Choice<PlannedMosaic>
        do {
            choice = try MosaicAnchor.choose(
                count: candidates.count, sampled: sampled,
                // Separate canvases may each fit where the union does not.
                limitIsFatal: true,
                open: { candidate, sample in
                    let (job, url) = candidates[candidate]
                    let request = jobs[job].request
                    return try StackNativeOpener.openJointCanvas(
                        channels: channels(anchorJob: job, anchor: url, sample: sample),
                        optionsJSON: try preparedOptions(job, report: report).json,
                        matchesBackgrounds: request.options.appliesMosaicBackgroundMatching,
                        maximumMegasamples: request.options.maximumCanvasMegasamples, cancellation: cancellation)
                },
                judge: { plan, count in MosaicShortfall.read(plan.planningNotes, plannedLights: count) },
                plannedLights: { candidate, sample in
                    channels(anchorJob: candidates[candidate].job, anchor: candidates[candidate].url, sample: sample)
                        .reduce(0) { $0 + $1.paths.count }
                },
                report: report)
        } catch ImageStackError.core(let message) where MosaicAnchor.preventsSharing(message) {
            // Separate canvases need less memory and no overlap between
            // filters, and are what every filter got before they shared.
            for job in jobs.indices {
                separate[job] = "The filters could not share one canvas (\(MosaicAnchor.sentence(message))), "
                    + "so this output has its own pixel grid."
            }
            return
        }

        let (anchorJob, anchor) = candidates[choice.winner]
        inputs[anchorJob] = MosaicAnchor.starting(with: anchor, inputs[anchorJob])
        geometryAnchor = anchor.lastPathComponent
        let geometryNote = MosaicAnchor.note(choice, names: candidates.map(\.url.lastPathComponent))
        remaining = jobs.indices.filter { $0 != anchorJob }

        // The union places lights by their stars alone. This filter's own
        // lights must also overlap one another to be matched in brightness.
        let own = MosaicShortfall(unplaced: choice.plan.unplacedOnSharedCanvas, total: inputs[anchorJob].count)
        if !own.isExcessive {
            ready = (anchorJob, .success(MosaicOpening(plan: choice.plan, inputs: inputs[anchorJob],
                options: try preparedOptions(anchorJob, report: report), anchorNote: geometryNote)))
            return
        }
        defer { choice.plan.close() }
        let source = try choice.plan.canvas()
        if try !place(anchorJob, on: source, report: report) { try handOff(from: source, report: report) }
        if let next = ready, case .success(var opening) = next.opening {
            opening.anchorNote = MosaicAnchor.join(geometryNote, opening.anchorNote)
            ready = (next.job, .success(opening))
        }
    }

    /// Starts the next filter on `source`'s grid before that stack is finished
    /// and released. A filter that does not reach this canvas is left to its
    /// own and the one after it is tried. Any other failure surfaces when the
    /// filter's turn comes, after the current output is written.
    func handOff(from source: MosaicCanvasSource, report: (String) -> Void) throws {
        while !remaining.isEmpty {
            if try place(remaining.removeFirst(), on: source, report: report) { return }
        }
    }

    /// False when the canvas cannot take at least half of the filter's lights,
    /// which its own canvas may.
    private func place(_ job: Int, on source: MosaicCanvasSource, report: (String) -> Void) throws -> Bool {
        let title = jobs[job].group.title
        let request = jobs[job].request
        let lights = inputs[job]
        do {
            let prepared = try preparedOptions(job, report: report)
            report("Placing \(title) on the shared canvas…")
            // The first light anchors this filter's brightness. The open fails
            // when it does not register, and leaves out every light that no
            // overlap connects to it.
            let anchors = MosaicAnchor.isPinned(request) || request.inputsArePrestacked
                ? [lights[0]] : MosaicAnchor.candidates(lights)
            let misfit: String
            do {
                let choice: MosaicAnchor.Choice<PlannedMosaic> = try MosaicAnchor.choose(
                    count: anchors.count, sampled: false, limitIsFatal: true,
                    open: { candidate, _ in
                        try StackNativeOpener.openOnCanvas(source,
                            paths: MosaicAnchor.starting(with: anchors[candidate], lights).map(\.path),
                            optionsJSON: prepared.json, calibration: request.calibration,
                            matchesBackgrounds: request.options.appliesMosaicBackgroundMatching, cancellation: cancellation)
                    },
                    judge: { plan, count in MosaicShortfall(unplaced: plan.unplacedOnSharedCanvas, total: count) },
                    plannedLights: { _, _ in lights.count },
                    report: { _ in })
                let fitting = lights.count - choice.plan.unplacedOnSharedCanvas
                if fitting >= 2, fitting * 2 >= lights.count {
                    let anchor = anchors[choice.winner]
                    inputs[job] = MosaicAnchor.starting(with: anchor, lights)
                    let note = choice.winner == 0 ? nil
                        : "\(anchors[0].lastPathComponent) "
                            + (choice.originalFailure.map { "could not be placed on the shared canvas (\(MosaicAnchor.sentence($0)))" }
                                ?? "left \(choice.original.unplaced) of this filter's \(lights.count) lights off the shared canvas")
                            + ", so \(anchor.lastPathComponent) anchors this filter's brightness instead."
                    ready = (job, .success(MosaicOpening(plan: choice.plan, inputs: inputs[job],
                        options: prepared, anchorNote: note)))
                    return true
                }
                choice.plan.close()
                misfit = "only \(fitting) of its \(lights.count) lights fit there"
            } catch ImageStackError.core(let message) where MosaicAnchor.isAnchorFailure(message) {
                misfit = MosaicAnchor.sentence(message)
            }
            separate[job] = "\(title) could not be placed on the canvas of the other filters (\(misfit)), "
                + "so this output has its own pixel grid."
            return false
        } catch {
            if error is CancellationError || cancellation.isCancelled { throw CancellationError() }
            ready = (job, .failure(error))
            return true
        }
    }
}
