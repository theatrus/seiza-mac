import XCTest

@testable import Seiza

/// Exposures of a strip of synthetic sky. Exposures of the same sky register
/// where they overlap; a different sky shares no stars.
private struct SkyFixture {
    static let side = 256
    static let sky: UInt64 = 1
    static let otherSky: UInt64 = 2
    // Where exposures start along the strip: two panels, and one between them.
    static let twoPanels = [0, 2, 150, 152]
    static let between = [70, 72, 74]

    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("seiza-shared-canvas-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    private struct Random {
        var state: UInt64
        mutating func next() -> Double {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
        }
    }

    /// `left` is where the exposure starts along the strip; a later `minute` is newer.
    func write(_ name: String, sky: UInt64 = SkyFixture.sky, left: Int, minute: Int, strip: Int = 720,
               side: Int = SkyFixture.side, channels: Int = 1) throws -> URL {
        var pixels = [Float](repeating: 0, count: side * side)
        var noise = Random(state: sky &* 1_000_003 &+ UInt64(left * 1_009 + minute * 31 + 17))
        var positions = Random(state: 4_000 + sky)
        pixels.withUnsafeMutableBufferPointer { pixels in
            for index in 0..<pixels.count {
                pixels[index] = Float(1_000 + Double(index % side + left) * 0.02 + Double(index / side) * 0.03
                    + (noise.next() - 0.5) * 40)
            }
            // About fifty irregular stars in every exposure-sized stretch.
            for _ in 0..<(50 * strip / side) {
                let starX = positions.next() * Double(strip) - Double(left)
                let starY = 12 + positions.next() * Double(side - 24)
                let peak = 3_000 + positions.next() * 5_000
                let columns = max(0, Int(starX) - 9)..<max(0, min(side, Int(starX) + 10), max(0, Int(starX) - 9))
                for y in max(0, Int(starY) - 9)..<min(side, Int(starY) + 10) {
                    for x in columns where x < side {
                        let dx = Double(x) - starX, dy = Double(y) - starY
                        pixels[y * side + x] += Float(peak * exp(-(dx * dx + dy * dy) / 5.12))
                    }
                }
            }
        }
        var cards = ["SIMPLE  =                    T", "BITPIX  =                  -32",
            String(format: "NAXIS   = %20d", channels == 1 ? 2 : 3),
            String(format: "NAXIS1  = %20d", side), String(format: "NAXIS2  = %20d", side)]
        if channels > 1 { cards.append(String(format: "NAXIS3  = %20d", channels)) }
        cards += ["EXPTIME =                   60", "IMAGETYP= 'Light Frame'",
            String(format: "DATE-OBS= '2026-03-01T%02d:%02d:00'", minute / 60, minute % 60), "END"]
        var fits = Data(cards.map { $0.padding(toLength: 80, withPad: " ", startingAt: 0) }.joined().utf8)
        fits.append(Data(repeating: 0x20, count: 2_880 - fits.count))
        let words = pixels.map { $0.bitPattern.bigEndian }
        for _ in 0..<channels { words.withUnsafeBytes { fits.append(contentsOf: $0) } }
        fits.append(Data(repeating: 0, count: (2_880 - fits.count % 2_880) % 2_880))
        let url = root.appendingPathComponent(name + ".fits")
        try fits.write(to: url)
        return url
    }

    func panels(_ name: String, _ lefts: [Int], minute: Int, sky: UInt64 = SkyFixture.sky) throws -> [URL] {
        try lefts.enumerated().map { try write("\(name)-\($0.offset)", sky: sky, left: $0.element, minute: minute + $0.offset) }
    }

    static func options(removesTransients: Bool = false) -> ImageStackOptions {
        var options = ImageStackOptions()
        options.selectCanvasMode(.expanded, keepingOverlap: false)
        options.maximumCanvasMegasamples = 8
        options.removesTransients = removesTransients
        options.useGPU = false
        return options
    }

    func jobs(_ name: String, sharing key: String?, options: ImageStackOptions = SkyFixture.options(),
              references: [Int: URL] = [:], _ filters: [[URL]]) -> [ImageStackJob] {
        let titles = ["Wide", "Middle", "Third"]
        return filters.enumerated().map { index, lights in
            ImageStackJob(group: ImageStackGroup(id: "filter-\(index)", filter: nil, inputs: lights, fieldTitle: titles[index]),
                request: ImageStackRequest(inputs: lights, output: root.appendingPathComponent("\(name)-\(index).fits"),
                    options: options, calibration: ImageStackCalibration(), mosaicReference: references[index],
                    sharedCanvasKey: key))
        }
    }

    func stack(_ jobs: [ImageStackJob], cancellation: ImageStackCancellation = .init(),
               progress: @Sendable (ImageStackProgress) -> Void = { _ in }) throws -> ImageStackBatchResult {
        try ImageStackBatchEngine.stack(request: ImageStackBatchRequest(jobs: jobs),
            cancellation: cancellation, progress: progress)
    }
}

/// The size and pixels of a stacked output.
private struct StackedImage {
    let width: Int
    let height: Int
    let values: [Float]

    init(_ url: URL) throws {
        let data = try Data(contentsOf: url)
        var axes: [String: Int] = [:]
        var offset = 0
        var ended = false
        while !ended {
            for card in 0..<36 {
                let start = offset + card * 80
                let text = String(decoding: data[start..<(start + 80)], as: UTF8.self)
                if text.hasPrefix("END     ") { ended = true }
                if text.hasPrefix("NAXIS") || text.hasPrefix("BITPIX") {
                    axes[text.prefix(8).trimmingCharacters(in: .whitespaces)] =
                        Int(text.dropFirst(10).prefix(20).trimmingCharacters(in: .whitespaces))
                }
            }
            offset += 2_880
        }
        width = try XCTUnwrap(axes["NAXIS1"])
        height = try XCTUnwrap(axes["NAXIS2"])
        XCTAssertEqual(axes["BITPIX"], -32)
        let start = offset
        values = data.withUnsafeBytes { bytes in
            (0..<(axes["NAXIS1"]! * axes["NAXIS2"]!)).map {
                Float(bitPattern: UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: start + $0 * 4, as: UInt32.self)))
            }
        }
    }

    var size: [Int] { [width, height] }

    func brightestPixel(columns: Range<Int>) -> [Int] {
        var best = (value: -Float.infinity, x: 0, y: 0)
        for y in 0..<height {
            for x in columns where values[y * width + x] > best.value { best = (values[y * width + x], x, y) }
        }
        return [best.x, best.y]
    }
}

/// Records progress messages from the synchronous engine.
private final class Messages: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ message: String) { lock.withLock { values.append(message) } }
    func contains(_ text: String) -> Bool { lock.withLock { values.contains { $0.contains(text) } } }
}

final class SharedMosaicCanvasTests: XCTestCase {
    private func lights(_ count: Int) -> [URL] {
        (0..<count).map { URL(fileURLWithPath: String(format: "/tmp/light-%03d.fits", $0)) }
    }

    func testPlannerShortfallIsReadFromTheCoreNoteAndJudgedByShare() {
        let most = MosaicShortfall.read(
            ["252 of 442 lights did not join the canvas, which holds 1 panel, and are rejected when pushed"], plannedLights: 442)
        XCTAssertEqual(most, MosaicShortfall(unplaced: 252, total: 442))
        XCTAssertTrue(most.isExcessive)
        let few = MosaicShortfall.read(["Another note.",
            "2 of 30 lights did not join the canvas, which holds 3 panels, and are rejected when pushed",
            "6 channel lights could not register or normalize on the shared canvas and will be rejected when pushed"], plannedLights: 12)
        XCTAssertEqual(few, MosaicShortfall(unplaced: 2, total: 30))
        XCTAssertFalse(few.isExcessive)
        XCTAssertEqual(MosaicShortfall.read(["9 of 4 lights did not join the canvas"], plannedLights: 9),
            MosaicShortfall(unplaced: 0, total: 9))
        // One or two strays are not the anchor's fault, unless that is most of a tiny set.
        for (unplaced, total, excessive) in [(2, 19, false), (1, 5, false), (3, 29, true), (3, 30, false), (2, 4, true), (0, 0, false)] {
            XCTAssertEqual(MosaicShortfall(unplaced: unplaced, total: total).isExcessive, excessive, "\(unplaced) of \(total)")
        }
        XCTAssertTrue(MosaicShortfall(unplaced: 4, total: 30).isClearlyBetter(than: MosaicShortfall(unplaced: 7, total: 30)))
        XCTAssertFalse(MosaicShortfall(unplaced: 4, total: 32).isClearlyBetter(than: MosaicShortfall(unplaced: 5, total: 32)))
    }

    func testSamplesSpanTheCaptureOrderAndCandidatesStartWithTheDefault() {
        let all = lights(100)
        let sample = MosaicAnchor.sample(all, count: 32)
        XCTAssertEqual(sample.count, 32)
        XCTAssertEqual(Set(sample).count, 32)
        XCTAssertEqual(sample.first, all.first)
        XCTAssertEqual(sample.last, all.last)
        XCTAssertEqual(MosaicAnchor.sample(Array(all.prefix(5)), count: 32), Array(all.prefix(5)))
        XCTAssertEqual(MosaicAnchor.candidates(all), [all[0], all[50], all[25], all[75]])
        XCTAssertEqual(MosaicAnchor.candidates(Array(all.prefix(2))), Array(all.prefix(2)))
    }

    func testOnlyAnchorFailuresAreRetriedAndLossesAreExplained() {
        XCTAssertTrue(MosaicAnchor.isAnchorFailure("cannot expand: 2 frame(s) could not join the overlapping mosaic; a.fits"))
        XCTAssertTrue(MosaicAnchor.isAnchorFailure("channel anchor could not join the shared canvas: no match"))
        XCTAssertTrue(MosaicAnchor.isAnchorFailure("reference frame has only 4 usable stars; need at least 6"))
        XCTAssertFalse(MosaicAnchor.isAnchorFailure("expanded canvas 10x10 exceeds the limit of 1 samples"))
        XCTAssertTrue(MosaicAnchor.preventsSharing("expanded canvas 10x10 exceeds the limit of 1 samples"))
        XCTAssertTrue(MosaicAnchor.preventsSharing("a.fits has a different channel count"))
        XCTAssertFalse(MosaicAnchor.preventsSharing("a.fits could not be read"))

        let dispositions = [
            ImageStackDisposition(source: "a", accepted: true, reason: nil),
            ImageStackDisposition(source: "b", accepted: false, reason: "too few stars"),
            ImageStackDisposition(source: "c", accepted: false, reason: "no panel matched."),
            ImageStackDisposition(source: "d", accepted: false, reason: "no panel matched."),
        ]
        XCTAssertEqual(MosaicAnchor.rejectionWarning(dispositions, rejected: 3, total: 4, pinnedReference: false),
            "3 of 4 lights were not stacked. Most common reason (2 lights): no panel matched.")
        XCTAssertTrue(MosaicAnchor.rejectionWarning(dispositions, rejected: 3, total: 4, pinnedReference: true)?
            .contains("chosen mosaic reference") == true)
        XCTAssertNil(MosaicAnchor.rejectionWarning(dispositions, rejected: 1, total: 10, pinnedReference: true))
    }

    func testAFilterDoesNotRepeatWhatTheFilterBeforeItLeftOut() {
        let union = "2 of 30 lights did not join the canvas, which holds 3 panels, and are rejected when pushed"
        let six = "6 channel lights could not register or normalize on the shared canvas and will be rejected when pushed"
        XCTAssertEqual(StackNativeOpener.ownNotes([union, six], inherited: 0).unplaced, 6)
        let inherited = StackNativeOpener.ownNotes([union, six], inherited: 2)
        XCTAssertEqual(inherited.notes, [union])
        XCTAssertEqual(inherited.unplaced, 0)
        // The same count twice is two filters, not one.
        let own = StackNativeOpener.ownNotes([union, six, six], inherited: 2)
        XCTAssertEqual(own.notes, [union, six])
        XCTAssertEqual(own.unplaced, 6)
    }

    func testSharedCanvasOptionsChannelsAndBudget() throws {
        var options = SkyFixture.options()
        for gpu in [false, true] {
            options.useGPU = gpu
            let json = try ImageStackOptions.accumulatingInMemory(String(decoding: options.jsonData, as: UTF8.self))
            let value = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            XCTAssertEqual((value["gpu"] as? [String: Any])?["enabled"] as? Bool, gpu)
            XCTAssertEqual((value["gpu"] as? [String: Any])?["accumulator"] as? Bool, false)
        }
        func fields(_ calibration: ImageStackCalibration) throws -> Set<String> {
            let data = try JSONEncoder().encode(MosaicCanvasChannel(paths: ["/a.fits"], calibration: calibration))
            return Set(try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
        }
        XCTAssertEqual(try fields(.init()), ["paths"])
        let master = URL(fileURLWithPath: "/m.fits")
        XCTAssertEqual(try fields(.init(bias: master, dark: master, flat: master, overridesDarkExposure: true)),
            ["paths", "bias", "dark", "flat", "darkExposureSeconds"])
        // The next filter is placed while the previous stack is still open.
        XCTAssertEqual(try MosaicCanvasBudget.automaticLimit(availableBytes: 16_000_000_000, sharedCanvas: true), 200)

        let fixed = ImageStackRequest(inputs: lights(2), output: master, options: .init(), calibration: .init(), sharedCanvasKey: "")
        XCTAssertThrowsError(try fixed.validate())
    }

    // MARK: - Choosing an anchor

    private final class FakePlan: MosaicPlan {
        let candidate: Int
        let sample: Bool
        let unplaced: Int
        private(set) var closed = false
        init(_ candidate: Int, _ sample: Bool, _ unplaced: Int) {
            self.candidate = candidate
            self.sample = sample
            self.unplaced = unplaced
        }
        func close() { closed = true }
    }

    private static let noAnchor = -1, overLimit = -2

    /// Runs the choice over 300 lights with scripted plans: how many lights
    /// each candidate leaves out on the sample of 30 and in full.
    private func choose(_ sampled: [Int]?, _ full: [Int], limitIsFatal: Bool = false)
        -> (choice: MosaicAnchor.Choice<FakePlan>?, failure: String?, plans: String) {
        var opened: [FakePlan] = []
        var plans: [String] = []
        var choice: MosaicAnchor.Choice<FakePlan>?
        var failure: String?
        do {
            let made: MosaicAnchor.Choice<FakePlan> = try MosaicAnchor.choose(
                count: full.count, sampled: sampled != nil, limitIsFatal: limitIsFatal,
                open: { candidate, sample in
                    XCTAssertTrue(opened.allSatisfy(\.closed), "Never two canvases at once")
                    plans.append((sample ? "s" : "f") + "\(candidate)")
                    let unplaced = sample ? sampled![candidate] : full[candidate]
                    if unplaced == Self.noAnchor { throw ImageStackError.core("1 frame(s) could not join the overlapping mosaic") }
                    if unplaced == Self.overLimit { throw ImageStackError.core("expanded canvas 9x9 exceeds the limit of 1 samples.") }
                    let plan = FakePlan(candidate, sample, unplaced)
                    opened.append(plan)
                    return plan
                },
                judge: { plan, count in MosaicShortfall(unplaced: plan.unplaced, total: count) },
                plannedLights: { _, sample in sample ? 30 : 300 },
                report: { _ in })
            XCTAssertFalse(made.plan.closed)
            XCTAssertFalse(made.plan.sample)
            XCTAssertEqual(made.winner, made.plan.candidate)
            choice = made
        } catch { failure = error.localizedDescription }
        XCTAssertTrue(opened.allSatisfy { $0 === choice?.plan || $0.closed })
        return (choice, failure, plans.joined(separator: " "))
    }

    func testTheAnchorIsReplacedOnlyByAClearlyBetterOne() {
        let none = Self.noAnchor, limit = Self.overLimit
        let cases: [(sampled: [Int]?, full: [Int], winner: Int, plans: String)] = [
            // A good default is planned once, whatever the others would do.
            (nil, [5, 0, 0], 0, "f0"),
            ([1, 0, 0], [5, 0, 0], 0, "s0 f0"),
            // The first that places nearly everything wins.
            (nil, [150, 5, 0], 1, "f0 f1"),
            ([15, 1, 0], [150, 5, 0], 1, "s0 s1 f1"),
            // Otherwise the clearly better one, or the default.
            (nil, [200, 150, 100], 2, "f0 f1 f2 f2"),
            (nil, [150, 140, 145], 0, "f0 f1 f2 f0"),
            // A sample that misses the bridge does not condemn the default.
            ([15, 15, 15], [0, 0, 0], 0, "s0 s1 s2 f0"),
            ([15, 15, 10], [150, 0, 50], 2, "s0 s1 s2 f0 f2"),
            // Failed anchors are passed over.
            (nil, [none, 5, 0], 1, "f0 f1"),
            (nil, [150, limit, limit], 0, "f0 f1 f2 f0"),
            ([15, 1, 0], [150, limit, 0], 2, "s0 s1 f1 f0 f2"),
        ]
        for item in cases {
            let result = choose(item.sampled, item.full)
            XCTAssertNil(result.failure, item.plans)
            XCTAssertEqual(result.choice?.winner, item.winner, item.plans)
            XCTAssertEqual(result.plans, item.plans)
        }
    }

    func testAnchorFailuresAndLimitsSayWhatThePersonCanActOn() throws {
        let none = Self.noAnchor, limit = Self.overLimit
        let names = ["a.fits", "b.fits", "c.fits"]
        XCTAssertTrue(choose(nil, [none, none, none]).failure?.contains("could not join") == true)
        XCTAssertTrue(choose([none, none, none], [none, none, none]).failure?.contains("could not join") == true)
        XCTAssertTrue(choose(nil, [none, limit, none]).failure?.contains("exceeds the limit") == true)
        // The default's own limit is final, and any limit is when sharing can be given up instead.
        XCTAssertEqual(choose(nil, [limit, 0, 0]).plans, "f0")
        XCTAssertEqual(choose(nil, [150, limit, 0], limitIsFatal: true).plans, "f0 f1")

        let kept = try XCTUnwrap(choose(nil, [150, limit, limit]).choice)
        XCTAssertTrue(MosaicAnchor.note(kept, names: names)?.contains("(expanded canvas 9x9 exceeds the limit of 1 samples). Raise") == true)
        let sampled = try XCTUnwrap(choose([15, 1, 0], [150, 5, 0]).choice)
        XCTAssertEqual(MosaicAnchor.note(sampled, names: names),
            "On a sample of 30 lights, anchoring the mosaic on a.fits left 15 of 30 lights off the canvas, so the canvas is anchored on b.fits instead.")
        XCTAssertNil(MosaicAnchor.note(try XCTUnwrap(choose(nil, [5, 0, 0]).choice), names: names))
    }

    // MARK: - Native mosaics

    func testFiltersOfOneMosaicShareOneGridOnlyWhenAsked() throws {
        let fixture = try SkyFixture()
        defer { fixture.remove() }
        // The first filter covers two panels, the second one pointing between them.
        let filters = [try fixture.panels("wide", SkyFixture.twoPanels, minute: 0),
                       try fixture.panels("middle", SkyFixture.between, minute: 10)]
        let separate = try fixture.stack(fixture.jobs("separate", sharing: nil, filters))
        let wideAlone = try StackedImage(separate.results[0].output), middleAlone = try StackedImage(separate.results[1].output)
        XCTAssertGreaterThan(wideAlone.width, middleAlone.width + 100)
        XCTAssertFalse(separate.results.contains { $0.referenceNote?.contains("One canvas shared") == true })

        let messages = Messages()
        let shared = try fixture.stack(fixture.jobs("shared", sharing: "", options: SkyFixture.options(removesTransients: true), filters)) {
            messages.append($0.message)
        }
        XCTAssertEqual(shared.results.map(\.output.lastPathComponent), ["shared-0.fits", "shared-1.fits"])
        XCTAssertEqual(shared.results.map(\.acceptedFrames), [4, 3])
        XCTAssertEqual(shared.rejectedFrames, 0)
        for result in shared.results {
            XCTAssertTrue(result.referenceNote?.contains("One canvas shared by Wide, Middle") == true, result.referenceNote ?? "")
            XCTAssertTrue(result.referenceNote?.contains("Expanded mosaic canvas") == true)
            XCTAssertNil(result.mosaicWarning)
            XCTAssertNil(result.transientNote)
            XCTAssertNotNil(result.mosaicDiagnostics?.coverage)
        }
        XCTAssertTrue(messages.contains("Placing Middle on the shared canvas"))
        let wide = try StackedImage(shared.results[0].output), middle = try StackedImage(shared.results[1].output)
        XCTAssertEqual(wide.size, middle.size)
        XCTAssertGreaterThanOrEqual(wide.width, wideAlone.width - 2)
        // The same star lands on the same pixel of both outputs.
        XCTAssertEqual(wide.brightestPixel(columns: 100..<300), middle.brightestPixel(columns: 100..<300))
    }

    func testASharedCanvasMatchesPanelBackgroundsAndCleansUp() throws {
        let fixture = try SkyFixture()
        defer { fixture.remove() }
        let filters = [try fixture.panels("wide", SkyFixture.twoPanels, minute: 0),
                       try fixture.panels("middle", SkyFixture.between, minute: 10)]
        var options = SkyFixture.options(removesTransients: true)
        options.matchesMosaicBackgrounds = true
        let batch = try fixture.stack(fixture.jobs("matched", sharing: "", options: options, filters))
        XCTAssertEqual(batch.results.map(\.acceptedFrames), [4, 3])
        XCTAssertEqual(try StackedImage(batch.results[0].output).size, try StackedImage(batch.results[1].output).size)
        for result in batch.results {
            XCTAssertTrue(result.matchedMosaicBackgrounds)
            XCTAssertFalse(result.referenceNote?.contains("Panel background matching is off") == true)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).count, 9)
    }

    /// The core keeps a stack's accumulator on the GPU only for frames of a
    /// megasample or more, and could not place another filter while one was there.
    func testLargeLightsShareACanvasWithTheGPUOn() throws {
        let fixture = try SkyFixture()
        defer { fixture.remove() }
        let filters = try ["first", "second"].enumerated().map { filter, name in
            try [0, 6, 500].enumerated().map { index, left in
                try fixture.write("\(name)-\(index)", left: left, minute: filter * 10 + index, strip: 1_700, side: 1_100)
            }
        }
        var options = SkyFixture.options()
        options.useGPU = true
        let batch = try fixture.stack(fixture.jobs("gpu", sharing: "", options: options, filters))
        XCTAssertEqual(batch.results.map(\.acceptedFrames), [3, 3])
        XCTAssertEqual(try StackedImage(batch.results[0].output).size, try StackedImage(batch.results[1].output).size)
    }

    func testAnAnchorThatConnectsNothingIsReplacedUnlessItWasPicked() throws {
        let fixture = try SkyFixture()
        defer { fixture.remove() }
        // The newest light, the default anchor, looks at another part of the sky.
        let lights = try fixture.panels("light", [0, 3, 6, 9, 12], minute: 0)
            + [try fixture.write("elsewhere", sky: SkyFixture.otherSky, left: 0, minute: 30)]
        let result = try XCTUnwrap(fixture.stack(fixture.jobs("guarded", sharing: nil, [lights])).results.first)
        XCTAssertEqual(result.acceptedFrames, 5)
        XCTAssertEqual(result.rejectedFrames, 1)
        XCTAssertTrue(result.mosaicWarning?.contains("mosaic on elsewhere.fits connected no other light") == true, result.mosaicWarning ?? "")
        XCTAssertTrue(result.mosaicWarning?.contains("so the canvas is anchored on light-") == true)
        XCTAssertTrue(result.referenceNote?.contains("Mosaic reference: light-") == true)

        let picked = fixture.jobs("picked", sharing: nil, references: [0: lights[5]], [lights])
        XCTAssertThrowsError(try fixture.stack(picked))
        XCTAssertFalse(FileManager.default.fileExists(atPath: picked[0].request.output.path))
    }

    func testALargeMosaicJudgesItsAnchorOnASample() throws {
        let fixture = try SkyFixture()
        defer { fixture.remove() }
        let count = MosaicAnchor.probeThreshold + 2
        let lights = try fixture.panels("light", (0..<(count - 1)).map { $0 % 6 * 2 }, minute: 0)
            + [try fixture.write("elsewhere", sky: SkyFixture.otherSky, left: 0, minute: 200)]
        let messages = Messages()
        let batch = try fixture.stack(fixture.jobs("sampled", sharing: nil, [lights])) { messages.append($0.message) }
        XCTAssertEqual(batch.acceptedFrames, count - 1)
        XCTAssertEqual(batch.rejectedFrames, 1)
        XCTAssertTrue(batch.results[0].mosaicWarning?.contains("On a sample of") == true, batch.results[0].mosaicWarning ?? "")
        XCTAssertTrue(messages.contains("Checking mosaic anchor 2 of 4 on a sample of lights"))
        XCTAssertFalse(messages.contains("Checking mosaic anchor 3 of 4"))
    }

    func testASharedCanvasIsAnchoredByAFilterThatConnectsItAndKeepsTheBatchOrder() throws {
        let fixture = try SkyFixture()
        defer { fixture.remove() }
        // The first filter's newest light can anchor neither the geometry nor
        // its own brightness, so both are taken from other lights.
        let first = try fixture.panels("first", SkyFixture.twoPanels, minute: 0)
            + [try fixture.write("elsewhere", sky: SkyFixture.otherSky, left: 0, minute: 30)]
        let second = try fixture.panels("second", SkyFixture.between, minute: 10)
        let batch = try fixture.stack(fixture.jobs("anchored", sharing: "", [first, second]))
        XCTAssertEqual(batch.results.map(\.output.lastPathComponent), ["anchored-0.fits", "anchored-1.fits"])
        XCTAssertEqual(batch.results.map(\.acceptedFrames), [4, 3])
        XCTAssertEqual(batch.results.map(\.rejectedFrames), [1, 0])
        XCTAssertEqual(try StackedImage(batch.results[0].output).size, try StackedImage(batch.results[1].output).size)
        XCTAssertTrue(batch.results[1].mosaicWarning?.contains("mosaic on elsewhere.fits connected no other light") == true)
        XCTAssertTrue(batch.results[1].referenceNote?.contains("geometry anchored on second-") == true)
        XCTAssertTrue(batch.results[0].mosaicWarning?.contains("elsewhere.fits could not be placed on the shared canvas") == true)
        XCTAssertTrue(batch.results[0].mosaicWarning?.contains("anchors this filter's brightness instead") == true)
    }

    func testAPickedReferenceAnchorsTheSharedGeometry() throws {
        let fixture = try SkyFixture()
        defer { fixture.remove() }
        let first = try fixture.panels("first", SkyFixture.twoPanels, minute: 0)
        let second = try fixture.panels("second", SkyFixture.between, minute: 10)
        let batch = try fixture.stack(fixture.jobs("picked", sharing: "", references: [1: second[0]], [first, second]))
        XCTAssertEqual(batch.results.map(\.acceptedFrames), [4, 3])
        for result in batch.results {
            XCTAssertTrue(result.referenceNote?.contains("geometry anchored on second-0.fits") == true, result.referenceNote ?? "")
        }
    }

    func testAFilterOfAnotherSkyGetsItsOwnCanvasAndTheRestStillShare() throws {
        let fixture = try SkyFixture()
        defer { fixture.remove() }
        let filters = [try fixture.panels("wide", SkyFixture.twoPanels, minute: 0),
                       try fixture.panels("island", SkyFixture.between, minute: 10, sky: SkyFixture.otherSky),
                       try fixture.panels("third", SkyFixture.between, minute: 20)]
        let batch = try fixture.stack(fixture.jobs("mixed", sharing: "", filters))
        XCTAssertEqual(batch.results.map(\.acceptedFrames), [4, 3, 3])
        let sizes = try batch.results.map { try StackedImage($0.output).size }
        XCTAssertEqual(sizes[0], sizes[2])
        XCTAssertNotEqual(sizes[0], sizes[1])
        XCTAssertTrue(batch.results[1].mosaicWarning?.contains("Middle could not be placed on the canvas of the other filters") == true)
        XCTAssertNil(batch.results[0].mosaicWarning)
        XCTAssertTrue(batch.results[2].referenceNote?.contains("One canvas shared by Wide, Third,") == true)
        XCTAssertFalse(batch.results[1].referenceNote?.contains("One canvas shared") == true)
    }

    func testMonochromeAndColorFiltersAreStackedSeparately() throws {
        let fixture = try SkyFixture()
        defer { fixture.remove() }
        let mono = try fixture.panels("mono", [0, 4, 8], minute: 0)
        let color = try [0, 4, 8].enumerated().map {
            try fixture.write("color-\($0.offset)", left: $0.element, minute: 10 + $0.offset, channels: 3)
        }
        let batch = try fixture.stack(fixture.jobs("mixed", sharing: "", [mono, color]))
        XCTAssertEqual(batch.results.map(\.acceptedFrames), [3, 3])
        for result in batch.results {
            XCTAssertTrue(result.mosaicWarning?.contains("has a different channel count") == true, result.mosaicWarning ?? "")
        }
    }

    func testAFilterThatFailsLaterLeavesTheOutputBeforeItSaved() throws {
        let fixture = try SkyFixture()
        defer { fixture.remove() }
        let first = try fixture.panels("first", SkyFixture.twoPanels, minute: 0)
        let second = try fixture.panels("second", SkyFixture.between, minute: 10)
        let jobs = fixture.jobs("late", sharing: "", [first, second])
        XCTAssertThrowsError(try fixture.stack(jobs, progress: { update in
            // The union read it; it is gone when the filter is placed.
            if update.message.contains("Placing Middle") { try? FileManager.default.removeItem(at: second[0]) }
        })) { XCTAssertTrue($0.localizedDescription.contains("Already saved: late-0.fits"), $0.localizedDescription) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: jobs[0].request.output.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: jobs[1].request.output.path))
    }

    func testCancellingWhileAFilterIsPlacedWritesNothing() throws {
        let fixture = try SkyFixture()
        defer { fixture.remove() }
        let jobs = fixture.jobs("cancelled", sharing: "", [try fixture.panels("first", [0, 4, 8], minute: 0),
                                                           try fixture.panels("second", [40, 44, 48], minute: 10)])
        let cancellation = ImageStackCancellation()
        XCTAssertThrowsError(try fixture.stack(jobs, cancellation: cancellation, progress: { update in
            if update.message.contains("Placing Middle") { cancellation.cancel() }
        }))
        XCTAssertTrue(cancellation.isCancelled)
        for job in jobs { XCTAssertFalse(FileManager.default.fileExists(atPath: job.request.output.path)) }
    }
}
