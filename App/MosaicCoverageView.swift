import CoreGraphics
import Foundation
import SwiftUI

struct MosaicCoverageView: View {
    let diagnostics: MosaicStackDiagnostics
    let canvasNote: String?
    let outputName: String?

    private static let palette: [(UInt8, UInt8, UInt8)] = [
        (23, 28, 41), (47, 99, 171), (20, 181, 167), (249, 198, 74), (233, 100, 75)
    ]
    private static let labels = ["Empty", "1", "2", "3", "4+"]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(outputName.map { "Coverage · \($0)" } ?? "Mosaic coverage")
                .font(.headline)
            if let coverage = diagnostics.coverage {
                if let image = Self.makeMap(coverage) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 200)
                        .accessibilityLabel("Mosaic coverage map")
                }
                HStack(spacing: 6) {
                    ForEach(Self.palette.indices, id: \.self) { index in
                        let (red, green, blue) = Self.palette[index]
                        let color = Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
                        VStack(spacing: 2) {
                            RoundedRectangle(cornerRadius: 2).fill(color).frame(height: 6)
                            Text(Self.labels[index])
                            Text(percent(Double(coverage.bins[index]) / Double(coverage.pixels)))
                                .monospacedDigit()
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                Text(coverage.channels > 1
                    ? "Inputs per pixel · share of full canvas · minimum across channels"
                    : "Inputs per pixel · share of full canvas")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 8) {
                    metric("Canvas covered", percent(coverage.fill))
                    if coverage.covered > 0 {
                        metric("Overlap", percent(coverage.overlap))
                            .help("Share of the covered area with two or more inputs")
                        metric("Mean depth", coverage.meanDepth.formatted(.number.precision(.fractionLength(2))))
                        metric("Peak depth", coverage.peak.formatted())
                    }
                }
            } else {
                Text("Coverage data unavailable.").foregroundStyle(.secondary)
            }
            if let median = diagnostics.medianRms, let worst = diagnostics.worstFit {
                Text(String(format: "Registration RMS · %.2f px median · %.2f px worst", median, worst.rms))
            }
            DisclosureGroup("Details") {
                VStack(alignment: .leading, spacing: 6) {
                    if let worst = diagnostics.worstFit, let source = worst.source, !source.isEmpty {
                        Text(String(format: "Highest registration RMS (%.2f px) · %@",
                                    worst.rms, URL(fileURLWithPath: source).lastPathComponent))
                    }
                    if let step = diagnostics.coverage?.medianSeamStep {
                        Text(String(format: "Estimated seam step · %.3g linear units (median absolute change at coverage edges)", step))
                    } else {
                        Text("Seam estimate unavailable.")
                    }
                    if let canvasNote { Text(canvasNote) }
                    if let cells = diagnostics.sensorRegions, cells.count == 9 {
                        DisclosureGroup("Lens fit by sensor region") { sensorGrid(cells) }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sensorGrid(_ cells: [MosaicResidualCell?]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(0..<3, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { column in
                            sensorCell(cells[row * 3 + column])
                        }
                    }
                }
            }
            Text("Sensor rows run from top to bottom in storage order. Each cell shows the highest RMS and its pair count among qualifying panels. A panel needs 12 matched pairs in that cell. No data means none qualified.")
        }
        .padding(.top, 6)
    }

    private func sensorCell(_ cell: MosaicResidualCell?) -> some View {
        VStack(spacing: 2) {
            if let cell {
                Text(String(format: "%.2f px", cell.rmsPixels)).font(.headline).monospacedDigit()
                Text("\(cell.pairs) pairs")
                Text("\(cell.panels) panel\(cell.panels == 1 ? "" : "s")")
            } else {
                Text("No data")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52)
        .background((cell?.rmsPixels ?? 0) >= 1 ? Color.orange.opacity(0.25) : Color.secondary.opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 4))
        .accessibilityElement(children: .combine)
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(1)))
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private static func makeMap(_ coverage: MosaicCoverage) -> CGImage? {
        var pixels = Data(capacity: coverage.map.count * 4)
        for index in coverage.map {
            let (red, green, blue) = palette[Int(index)]
            pixels.append(red)
            pixels.append(green)
            pixels.append(blue)
            pixels.append(255)
        }
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: coverage.width, height: coverage.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: coverage.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
