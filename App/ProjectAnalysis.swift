import AppKit
import SwiftUI

struct ProjectAnalysisProgress: Decodable, Sendable {
    let phase: String
    let completed: Int
    let total: Int
    let detail: String
    let path: String?

    var fraction: Double? {
        total > 0 ? min(max(Double(completed) / Double(total), 0), 1) : nil
    }

    func estimatedSeconds(elapsed: TimeInterval) -> Double? {
        guard completed >= 2, completed < total, elapsed > 0 else { return nil }
        return max(1, ceil(elapsed / Double(completed) * Double(total - completed)))
    }
}

final class ProjectAnalysisOperation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var latest: ProjectAnalysisProgress?
    private var phaseStarted: Date?

    func cancel() { lock.withLock { cancelled = true } }

    func checkCancellation() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }

    func report(_ update: ProjectAnalysisProgress) -> Bool {
        lock.withLock {
            guard !cancelled else { return false }
            if latest?.phase != update.phase { phaseStarted = Date() }
            latest = update
            return true
        }
    }

    func snapshot() -> (progress: ProjectAnalysisProgress?, phaseStarted: Date?) {
        lock.withLock { (latest, phaseStarted) }
    }
}

private let projectAnalysisProgressCallback: @convention(c) (
    UnsafePointer<CChar>?, UnsafeMutableRawPointer?
) -> Int32 = { json, context in
    guard let json, let context,
          let update = try? JSONDecoder().decode(ProjectAnalysisProgress.self,
            from: Data(bytes: json, count: strlen(json))) else { return 0 }
    let operation = Unmanaged<ProjectAnalysisOperation>.fromOpaque(context).takeUnretainedValue()
    return operation.report(update) ? 1 : 0
}

struct ProjectAnalysisReport: Sendable {
    let url: URL
    let measured: Int
    let total: Int
}

enum ProjectAnalysisService {
    private struct Request: Encodable { let inputs: [String] }
    private struct Output: Decodable { let html: String; let measured: Int; let total: Int }

    static func run(inputs: [URL], accessURLs: [URL], directory: URL,
                    operation: ProjectAnalysisOperation) throws -> ProjectAnalysisReport {
        try operation.checkCancellation()
        guard !inputs.isEmpty else { throw SeizaCoreError.message("Open a FITS or XISF collection first.") }
        let accessed = Set(inputs + accessURLs).filter { $0.startAccessingSecurityScopedResource() }
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }
        let request = String(decoding: try JSONEncoder().encode(Request(inputs: inputs.map(\.path))), as: UTF8.self)
        let retained = Unmanaged.passRetained(operation)
        defer { retained.release() }
        var error: UnsafeMutablePointer<CChar>?
        let value = request.withCString {
            seiza_mac_analyze_project_json($0, projectAnalysisProgressCallback, retained.toOpaque(), &error)
        }
        defer {
            if let value { seiza_string_free(value) }
            if let error { seiza_string_free(error) }
        }
        try operation.checkCancellation()
        guard let value else {
            throw SeizaCoreError.message(CalibrationService.takeOwnedError(&error, fallback: "Could not analyze the collection."))
        }
        let output = try JSONDecoder().decode(Output.self, from: Data(bytes: value, count: strlen(value)))
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let destination = directory.appendingPathComponent("seiza-analysis-\(id).html")
        let staging = directory.appendingPathComponent(".seiza-analysis-\(id).tmp")
        defer { try? files.removeItem(at: staging) }
        try Data(output.html.utf8).write(to: staging, options: .withoutOverwriting)
        try operation.checkCancellation()
        try files.moveItem(at: staging, to: destination)
        return ProjectAnalysisReport(url: destination, measured: output.measured, total: output.total)
    }
}

struct ProjectAnalysisSheet: View {
    let inputs: [URL]
    let accessURLs: [URL]
    @Environment(\.dismiss) private var dismiss
    @State private var operation = ProjectAnalysisOperation()
    @State private var report: ProjectAnalysisReport?
    @State private var message: String?
    @State private var running = true
    @State private var cancelling = false
    @State private var started = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Analysis Report").font(.headline)
            if running {
                TimelineView(.periodic(from: started, by: 0.25)) { timeline in
                    let current = operation.snapshot()
                    if cancelling {
                        Text("Cancelling after the current operation…")
                        ProgressView()
                    } else if let progress = current.progress {
                        let phase = progress.phase == "frames" ? "Frame analysis" : "Depth calculation"
                        if let fraction = progress.fraction {
                            ProgressView("\(phase) · \(progress.completed) of \(progress.total)", value: fraction)
                        } else {
                            ProgressView()
                        }
                        Text(progress.detail)
                        if let path = progress.path {
                            Text(URL(fileURLWithPath: path).lastPathComponent).lineLimit(1).truncationMode(.middle)
                        }
                        if let phaseStarted = current.phaseStarted,
                           let seconds = progress.estimatedSeconds(elapsed: timeline.date.timeIntervalSince(phaseStarted)) {
                            Text("About \(Int(seconds)) seconds left in this phase").foregroundStyle(.secondary)
                        }
                    } else {
                        ProgressView("Preparing \(inputs.count) images…")
                    }
                    Text("Elapsed \(Int(max(0, timeline.date.timeIntervalSince(started)))) seconds")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Text("Use images from one panel or pointing.").foregroundStyle(.secondary)
            } else if let report {
                Text("Measured \(report.measured) of \(report.total) source images.")
            }
            if let message { Text(message).textSelection(.enabled) }
            HStack {
                Spacer()
                if running {
                    Button("Cancel") { cancelling = true; operation.cancel() }
                        .keyboardShortcut(.cancelAction).disabled(cancelling)
                } else {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    if let report {
                        Button("Open Report") {
                            if NSWorkspace.shared.open(report.url) { dismiss() }
                            else { message = "Could not open the browser. The report is saved at \(report.url.path)." }
                        }.keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 470)
        .interactiveDismissDisabled(running)
        .task { await analyze() }
    }

    @MainActor private func analyze() async {
        let operation = operation
        let inputs = inputs
        let accessURLs = accessURLs
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            let directory = support.appendingPathComponent("Seiza/AnalysisReports", isDirectory: true)
            report = try await withTaskCancellationHandler {
                try await Task.detached(priority: .userInitiated) {
                    try ProjectAnalysisService.run(inputs: inputs, accessURLs: accessURLs,
                        directory: directory, operation: operation)
                }.value
            } onCancel: {
                operation.cancel()
            }
        } catch is CancellationError {
            message = "Analysis stopped before saving a report."
        } catch {
            message = error.localizedDescription
        }
        running = false
    }
}
