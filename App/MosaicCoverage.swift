import Foundation

struct MosaicCoverage: Sendable {
    let width: Int
    let height: Int
    let map: [UInt8]
    let bins: [Int]
    let contributions: UInt64
    let peak: UInt32
    let channels: Int
    let medianSeamStep: Double?

    var pixels: Int { bins.reduce(0, +) }
    var covered: Int { pixels - bins[0] }
    var fill: Double { Double(covered) / Double(pixels) }
    var overlap: Double { covered == 0 ? 0 : 1 - Double(bins[1]) / Double(covered) }
    var meanDepth: Double { covered == 0 ? 0 : Double(contributions) / Double(covered) }

    // The planes stay borrowed only while the owning snapshot is alive.
    static func read(_ snapshot: OpaquePointer, cancellation: ImageStackCancellation) throws -> Self? {
        let width = seiza_stack_snapshot_width(snapshot)
        let height = seiza_stack_snapshot_height(snapshot)
        let channels = seiza_stack_snapshot_channels(snapshot)
        guard width > 0, height > 0, channels > 0 else { return nil }
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        let (length, sampleOverflow) = pixels.multipliedReportingOverflow(by: channels)
        guard !pixelOverflow, !sampleOverflow, length == seiza_stack_snapshot_data_length(snapshot),
              let counts = seiza_stack_snapshot_coverage(snapshot),
              let image = seiza_stack_snapshot_image(snapshot) else { return nil }
        return try analyze(width: width, height: height, channels: channels,
            counts: UnsafeBufferPointer(start: counts, count: length),
            image: UnsafeBufferPointer(start: image, count: length),
            isCancelled: { cancellation.isCancelled })
    }

    static func analyze(width: Int, height: Int, channels: Int,
                        counts: UnsafeBufferPointer<UInt32>, image: UnsafeBufferPointer<Float>,
                        isCancelled: () -> Bool = { false }) throws -> Self {
        let maxSide = 640
        let block = (max(width, height) - 1) / maxSide + 1
        let columns = (width - 1) / block + 1
        let rows = (height - 1) / block + 1
        let binCount = 5
        let rowStride = width * channels
        var map = [UInt8](repeating: 0, count: columns * rows)
        var bins = [Int](repeating: 0, count: binCount)
        var votes = [Int](repeating: 0, count: columns * binCount)
        var contributions: UInt64 = 0
        var peak: UInt32 = 0

        // A color pixel is covered only to the depth of its least-covered channel.
        func depth(_ start: Int) -> UInt32 {
            var value = counts[start]
            for channel in 1..<channels { value = min(value, counts[start + channel]) }
            return value
        }

        for y in 0..<height {
            if isCancelled() { throw CancellationError() }
            let row = y * rowStride
            for x in 0..<width {
                let count = depth(row + x * channels)
                let bin = Int(min(count, 4))
                peak = max(peak, count)
                contributions += UInt64(count)
                bins[bin] += 1
                votes[x / block * binCount + bin] += 1
            }

            if (y + 1).isMultiple(of: block) || y == height - 1 {
                // Only the thumbnail is reduced. Each tile shows the most common depth category.
                for column in 0..<columns {
                    let start = column * binCount
                    var best = 0
                    for bin in 1..<binCount where votes[start + bin] > votes[start + best] { best = bin }
                    map[y / block * columns + column] = UInt8(best)
                }
                for index in votes.indices { votes[index] = 0 }
            }
        }

        var steps: [Double] = []
        func sampleSteps(start: Int, stride: Int, length: Int) {
            guard length >= 20 else { return }
            var strip = [Double](repeating: 0, count: 5)
            var levels = [Double](repeating: 0, count: 4)
            for position in 10...(length - 10) {
                if steps.count == 65_536 { break }
                let edge = start + position * stride
                let left = depth(edge - stride)
                let right = depth(edge)
                guard left != right, left > 0, right > 0 else { continue }

                // Two stable strips per side reject isolated holes. Their medians remove a linear gradient.
                var valid = true
                for band in levels.indices {
                    let expectedDepth = band < 2 ? left : right
                    for sample in strip.indices {
                        let index = edge + (band * strip.count + sample - 10) * stride
                        var value = 0.0
                        for channel in 0..<channels { value += Double(image[index + channel]) }
                        guard value.isFinite, depth(index) == expectedDepth else {
                            valid = false
                            break
                        }
                        strip[sample] = value / Double(channels)
                    }
                    if !valid { break }
                    strip.sort()
                    levels[band] = strip[2]
                }
                if valid {
                    steps.append(abs(1.5 * (levels[2] - levels[1]) - 0.5 * (levels[3] - levels[0])))
                }
            }
        }

        let spacing = max(8, block)
        for y in stride(from: spacing / 2, to: height, by: spacing) {
            if isCancelled() { throw CancellationError() }
            sampleSteps(start: y * rowStride, stride: channels, length: width)
        }
        for x in stride(from: spacing / 2, to: width, by: spacing) {
            if isCancelled() { throw CancellationError() }
            sampleSteps(start: x * channels, stride: rowStride, length: height)
        }
        steps.sort()
        let median: Double? = steps.count < 16 ? nil : (steps[(steps.count - 1) / 2] + steps[steps.count / 2]) / 2
        return Self(width: columns, height: rows, map: map, bins: bins, contributions: contributions,
                    peak: peak, channels: channels, medianSeamStep: median)
    }
}

/// Lens fit statistics for one cell of the 3 × 3 sensor grid.
struct MosaicResidualCell: Equatable, Sendable {
    let rmsPixels: Double
    let panels: Int
    let pairs: Int

    /// An older core or a resumed canvas has no grid. A nil cell only means
    /// this part of the sensor lacks enough matched pairs.
    static func readGrid(_ lens: Any) -> [MosaicResidualCell?]? {
        guard let lens = lens as? [String: Any],
              let cells = lens["sensorRegions"] as? [Any], cells.count == 9 else { return nil }
        var grid: [MosaicResidualCell?] = []
        for value in cells {
            if value is NSNull {
                grid.append(nil)
                continue
            }
            guard let cell = value as? [String: Any],
                  let rms = cell["rmsPixels"] as? Double, rms.isFinite, rms >= 0,
                  let panels = cell["panels"] as? Int, panels > 0,
                  let pairs = cell["pairs"] as? Int, pairs > 0 else { return nil }
            grid.append(MosaicResidualCell(rmsPixels: rms, panels: panels, pairs: pairs))
        }
        return grid
    }
}

struct MosaicStackDiagnostics: Sendable {
    struct Fit: Sendable {
        let source: String?
        let rms: Double
    }

    let coverage: MosaicCoverage?
    let medianRms: Double?
    let worstFit: Fit?
    let sensorRegions: [MosaicResidualCell?]?

    init(coverage: MosaicCoverage?, dispositions: [ImageStackDisposition],
         sensorRegions: [MosaicResidualCell?]? = nil) {
        self.coverage = coverage
        self.sensorRegions = sensorRegions
        // The anchor has no independent registration fit.
        let fits = dispositions.dropFirst().compactMap { disposition -> Fit? in
            guard disposition.accepted, let diagnostics = disposition.diagnostics,
                  diagnostics.matchedStars > 0, let rms = diagnostics.registrationRmsPixels,
                  rms.isFinite, rms >= 0 else { return nil }
            return Fit(source: disposition.source, rms: rms)
        }.sorted { $0.rms < $1.rms }
        medianRms = fits.isEmpty ? nil : (fits[(fits.count - 1) / 2].rms + fits[fits.count / 2].rms) / 2
        worstFit = fits.last
    }
}
