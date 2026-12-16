import Foundation
import SwiftUI

struct LightQualityRow: Identifiable, Sendable {
    struct Assessment: Decodable, Sendable {
        let status: String
        let reason: String
        let peers: Int
        let flags: [String]
    }

    struct Metrics: Decodable, Sendable {
        let stars: Double
        let fwhm: Double?
        let centerDrop: Double?
    }

    let url: URL
    let assessment: Assessment
    let metrics: Metrics?
    var id: URL { url }
    var flagged: Bool { assessment.status == "Review" }
    var unscored: Bool { assessment.status == "Unscored" }
    var priority: Int { flagged ? 0 : (unscored ? 1 : 2) }

    var details: String {
        guard let metrics else { return "" }
        var parts = [String(format: "%.0f stars", metrics.stars)]
        if let fwhm = metrics.fwhm { parts.append(String(format: "FWHM %.2f px", fwhm)) }
        if let drop = metrics.centerDrop { parts.append(String(format: "Outer − center %.2f ADU", drop)) }
        parts.append("\(assessment.peers) in field")
        return parts.joined(separator: "  ·  ")
    }
}

enum LightQualityService {
    static func panelLookup(_ analysis: SkyPanelAnalysis?) -> (URL) -> String? {
        var ids: [URL: String] = [:]
        for field in analysis?.fields ?? [] {
            for panel in field.panels {
                for frame in panel.frames { ids[frame.url] = panel.id }
            }
        }
        return { url in
            guard let id = ids[url], analysis?.sourcesUnchanged([url]) == true else { return nil }
            return id
        }
    }

    static func filter(for url: URL, fallback: String) -> String? {
        if let detected = ImageFilenameFilter.detect(in: url) { return detected.filenameSuffix }
        let name = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return ImageFilenameFilter.detect(in: URL(fileURLWithPath: name + ".fits"))?.filenameSuffix ?? name
    }

    private static func call(_ input: Any, measure: Bool) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: input)
        var error: UnsafeMutablePointer<CChar>?
        let response = String(decoding: data, as: UTF8.self).withCString { json in
            measure ? seiza_measure_light_quality_json(json, &error)
                    : seiza_classify_light_quality_json(json, &error)
        }
        guard let response else {
            throw ImageStackError.core(CalibrationService.takeOwnedError(&error,
                fallback: measure ? "Could not read this light." : "Could not compare the lights."))
        }
        defer { seiza_string_free(response) }
        CalibrationService.discardError(&error)
        return Data(bytes: response, count: strlen(response))
    }

    // Run off the main actor. Classification needs the complete native measurements,
    // including fields that are not rendered in the sheet.
    static func review(_ urls: [URL], fallback: String, panels: SkyPanelAnalysis?,
                       progress: (Int) -> Void) throws -> [LightQualityRow] {
        let panel = panelLookup(panels)
        var rows = [LightQualityRow?](repeating: nil, count: urls.count)
        var batch: [[String: Any]] = []
        var measured: [(Int, LightQualityRow.Metrics)] = []
        struct Measurement: Decodable { let metrics: LightQualityRow.Metrics }
        let decoder = JSONDecoder()
        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            defer { progress(index + 1) }
            var options: [String: String] = [:]
            options["panel"] = panel(url)
            let request: [String: Any] = ["path": url.path, "options": options]
            let data: Data
            do {
                data = try call(request, measure: true)
            } catch {
                rows[index] = LightQualityRow(url: url, assessment: .init(status: "Unscored",
                    reason: error.localizedDescription, peers: 0, flags: []), metrics: nil)
                continue
            }
            guard var item = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ImageStackError.core("Invalid light measurement.")
            }
            // The native filter option overrides the header. Fill only missing channels.
            if !(item["channel"] is String), let name = filter(for: url, fallback: fallback) {
                item["channel"] = name
            }
            measured.append((index, try decoder.decode(Measurement.self, from: data).metrics))
            batch.append(item)
        }
        try Task.checkCancellation()
        if !batch.isEmpty {
            let results = try decoder.decode([LightQualityRow.Assessment].self, from: call(batch, measure: false))
            try Task.checkCancellation()
            guard results.count == measured.count else { throw ImageStackError.core("Incomplete light quality results.") }
            for ((index, metrics), assessment) in zip(measured, results) {
                rows[index] = LightQualityRow(url: urls[index], assessment: assessment, metrics: metrics)
            }
        }
        return rows.compactMap { $0 }
    }
}

struct LightQualitySheet: View {
    let urls: [URL]
    let fallback: String
    let panels: SkyPanelAnalysis?
    let exclude: (Set<URL>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var completed = 0
    @State private var rows: [LightQualityRow]?
    @State private var failure: String?
    @State private var checked: Set<URL> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Frame quality").font(.title2.bold())
            if let rows {
                results(rows)
            } else if let failure {
                Text(failure).textSelection(.enabled)
            } else {
                ProgressView("Measured \(completed) of \(urls.count) lights",
                             value: Double(completed), total: Double(urls.count))
            }
            HStack {
                Spacer()
                Button(rows == nil && failure == nil ? "Cancel" : "Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if rows != nil {
                    Button("Exclude selected") {
                        exclude(checked)
                        dismiss()
                    }.disabled(checked.isEmpty)
                }
            }
        }
        .padding(22)
        .frame(width: 660)
        .task {
            let worker = Task.detached(priority: .userInitiated) { [urls, fallback, panels] in
                try LightQualityService.review(urls, fallback: fallback, panels: panels) { count in
                    Task { @MainActor in completed = count }
                }.sorted { $0.priority < $1.priority }
            }
            do {
                let results = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                rows = results
            } catch is CancellationError {
                return
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func results(_ rows: [LightQualityRow]) -> some View {
        let flagged = rows.filter(\.flagged)
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(flagged.count) flagged  ·  \(rows.filter(\.unscored).count) unscored  ·  \(rows.count) lights")
            Text("Check lights to leave out of this stack. Files stay on disk. Use Select All in Light Frames to restore them.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Select flagged") { checked = Set(flagged.map(\.url)) }.disabled(flagged.isEmpty)
                Button("Clear selection") { checked.removeAll() }.disabled(checked.isEmpty)
                Spacer()
                Text("\(checked.count) selected")
            }
            List(rows) { row in
                Toggle(isOn: Binding(get: { checked.contains(row.url) }, set: { selected in
                    if selected { checked.insert(row.url) } else { checked.remove(row.url) }
                })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.url.lastPathComponent).bold().lineLimit(1).truncationMode(.middle).help(row.url.path)
                        Text(row.assessment.reason.isEmpty ? row.assessment.status
                             : "\(row.assessment.status) · \(row.assessment.reason)")
                        if row.metrics != nil { Text(row.details).font(.caption).foregroundStyle(.secondary) }
                    }.padding(.vertical, 4)
                }.toggleStyle(.checkbox)
            }.frame(height: 330)
        }
    }
}
