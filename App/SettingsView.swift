import AppKit
import Sparkle
import SwiftUI

final class CatalogSetupController: ObservableObject {
    static let shared = CatalogSetupController()

    @Published private(set) var status: CatalogStatus?
    @Published private(set) var distanceStatus: DistanceCatalogStatus?
    @Published private(set) var installedPresets: Set<CatalogSetupPreset> = []
    /// The DR4 set as deep as the catalogs already installed; nil until the first status check.
    @Published private(set) var matchingPreset: CatalogSetupPreset?
    @Published private(set) var activePreset: CatalogSetupPreset?
    @Published private(set) var installVersion = 0
    @Published private(set) var progress: CatalogSetupProgress?
    @Published private(set) var isRunning = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var errorMessage: String?

    private var statusGeneration = 0

    func refreshStatus(preservingSetupError: Bool = false) {
        statusGeneration &+= 1
        let generation = statusGeneration
        let catalogURL = CatalogAccess.resolve()
        isRefreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let accessing = catalogURL?.startAccessingSecurityScopedResource() ?? false
            defer {
                if accessing { catalogURL?.stopAccessingSecurityScopedResource() }
            }
            let result = Result {
                let status = try SeizaCore.catalogStatus(catalogDirectory: catalogURL)
                let distances = try SeizaCore.distanceCatalogStatus(catalogDirectory: catalogURL)
                let root = catalogURL ?? URL(fileURLWithPath: status.directory, isDirectory: true)
                let installed = Set(CatalogSetupPreset.allCases.filter {
                    $0.isInstalled(root: root, usesDefaultDirectory: catalogURL == nil)
                })
                let matching = CatalogSetupPreset.matchingInstalledBase(root: root, usesDefaultDirectory: catalogURL == nil)
                return (status, distances, installed, matching)
            }
            DispatchQueue.main.async {
                guard let self, self.statusGeneration == generation else { return }
                self.isRefreshing = false
                switch result {
                case .success(let status):
                    self.status = status.0
                    self.distanceStatus = status.1
                    self.installedPresets = status.2
                    self.matchingPreset = status.3
                    if !preservingSetupError { self.errorMessage = nil }
                case .failure(let error):
                    if !preservingSetupError { self.errorMessage = error.localizedDescription }
                }
            }
        }
    }

    func install(_ preset: CatalogSetupPreset) {
        guard !isRunning else { return }
        let configuredPath = CatalogAccess.displayPath
        let catalogURL = CatalogAccess.resolve()
        guard configuredPath.isEmpty || catalogURL != nil else {
            errorMessage = "Seiza no longer has permission to write to the selected catalog directory. Choose it again."
            return
        }

        isRunning = true
        activePreset = preset
        errorMessage = nil
        progress = nil
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let accessing = catalogURL?.startAccessingSecurityScopedResource() ?? false
            defer {
                if accessing { catalogURL?.stopAccessingSecurityScopedResource() }
            }
            let result = Result {
                try SeizaCore.setupCatalogs(
                    catalogDirectory: catalogURL,
                    preset: preset
                ) { progress in
                    DispatchQueue.main.async { [weak self] in
                        guard self?.isRunning == true else { return }
                        self?.progress = progress
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRunning = false
                switch result {
                case .success:
                    self.installVersion += 1
                    self.refreshStatus()
                case .failure(let error):
                    if self.progress?.phase == .manifest { self.progress = nil }
                    self.errorMessage = error.localizedDescription
                    if preset == .parallaxDistances {
                        if (self.progress?.filesCompleted ?? 0) > 0 { self.installVersion += 1 }
                        self.refreshStatus(preservingSetupError: true)
                    }
                }
            }
        }
    }

    func clearError() {
        errorMessage = nil
    }

    private init() {}
}

struct CatalogComponentDisplay: Identifiable, Equatable {
    let id: String
    let title: String
    let available: Bool
    let path: String?

    static func entries(from status: CatalogStatus) -> [CatalogComponentDisplay] {
        [
            CatalogComponentDisplay(
                id: "stars",
                title: "Star catalog",
                available: status.starCatalog.available,
                path: status.starCatalog.path
            ),
            CatalogComponentDisplay(
                id: "blind-index",
                title: "Blind index",
                available: status.blindIndex.available,
                path: status.blindIndex.path
            ),
            CatalogComponentDisplay(
                id: "objects",
                title: "Deep-sky objects",
                available: status.objects.available,
                path: status.objects.path
            ),
            CatalogComponentDisplay(
                id: "transients",
                title: "Transients",
                available: status.transients.available,
                path: status.transients.path
            ),
            CatalogComponentDisplay(
                id: "minor-bodies",
                title: "Minor bodies",
                available: status.minorBodies.available,
                path: status.minorBodies.path
            ),
        ]
    }
}

struct SettingsView: View {
    let updateController: UpdateController
    @AppStorage("catalogDirectory") private var catalogDirectory = ""
    @AppStorage("gpuPlanningBudgetMiB") private var gpuPlanningBudgetMiB = 0
    @AppStorage("useGpuForStacking") private var useGpuForStacking = true
    @StateObject private var setup = CatalogSetupController.shared
    @State private var preset = CatalogSetupController.shared.matchingPreset ?? .gaiaDr4
    @State private var presetWasChosen = false
    @State private var selectionError: String?
    @StateObject private var rcAstro = RcAstroSettings.shared
    @State private var rcAstroError: String?

    var body: some View {
        Form {
            UpdateSettingsSection(controller: updateController)

            Section("Star separation") {
                LabeledContent("RC-Astro executable") {
                    Text(rcAstro.displayPath.isEmpty ? "Not selected" : rcAstro.displayPath)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = false
                        panel.allowsMultipleSelection = false
                        panel.message = "Choose your installed, licensed rc-astro command."
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        do { try rcAstro.save(url); rcAstroError = nil }
                        catch { rcAstroError = error.localizedDescription }
                    }
                    if !rcAstro.displayPath.isEmpty {
                        Button("Clear") { rcAstro.clear(); rcAstroError = nil }
                    }
                }
                Text("Used by StarXTerminator in every Parallax window and remembered across app launches. Requires your own RC-Astro installation and licence.")
                    .font(.caption).foregroundStyle(.secondary)
                if let rcAstroError { Text(rcAstroError).foregroundStyle(.red) }
                if !rcAstro.displayPath.isEmpty && rcAstro.resolve() == nil {
                    Text("The executable is unavailable or permission has expired. Choose it again.")
                        .foregroundStyle(.orange)
                }
            }

            Section("Stacking performance") {
                Toggle("Use GPU for stacking", isOn: $useGpuForStacking)
                TextField("GPU planning budget (MiB)", value: $gpuPlanningBudgetMiB, format: .number)
                    .onChange(of: gpuPlanningBudgetMiB) { _, value in gpuPlanningBudgetMiB = min(1_048_576, max(0, value)) }
                Text("0 chooses automatically. This is a soft planning budget, not a hard memory limit. New and resumed stacks use these settings, with CPU fallback. Active runs keep their captured settings. Results can differ slightly between modes.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Catalog location") {
                LabeledContent("Directory") {
                    HStack {
                        Text(displayPath)
                            .foregroundStyle(catalogDirectory.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Button("Choose…", action: chooseCatalogDirectory)
                            .disabled(setup.isRunning || setup.isRefreshing)
                        if !catalogDirectory.isEmpty {
                            Button("Use Default") {
                                CatalogAccess.reset()
                                catalogDirectory = ""
                                selectionError = nil
                                setup.clearError()
                                setup.refreshStatus()
                            }
                            .disabled(setup.isRunning || setup.isRefreshing)
                        }
                    }
                }

                if let status = setup.status {
                    LabeledContent("Plate solving") {
                        readinessLabel(
                            ready: status.readyForSolving,
                            readyText: "Ready",
                            missingText: "Setup required"
                        )
                    }
                    LabeledContent("Catalog overlays") {
                        readinessLabel(
                            ready: status.readyForOverlays,
                            readyText: "Ready",
                            missingText: "Incomplete"
                        )
                    }

                    ForEach(CatalogComponentDisplay.entries(from: status)) { component in
                        LabeledContent(component.title) {
                            VStack(alignment: .trailing, spacing: 2) {
                                Label(
                                    component.available ? "Ready" : "Not installed",
                                    systemImage: component.available
                                        ? "checkmark.circle.fill"
                                        : "exclamationmark.circle.fill"
                                )
                                .foregroundStyle(component.available ? .green : .orange)

                                if let path = component.path, !path.isEmpty {
                                    Text(NSString(string: path).abbreviatingWithTildeInPath)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                } else {
                    LabeledContent("Status") {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Checking catalogs")
                    }
                }

                HStack {
                    Spacer()
                    Button(action: { setup.refreshStatus() }) {
                        HStack(spacing: 6) {
                            if setup.isRefreshing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text("Refresh Status")
                        }
                    }
                    .disabled(setup.isRunning || setup.isRefreshing)
                }
            }

            Section("Catalog setup") {
                Picker("Package", selection: Binding(
                    get: { preset },
                    set: {
                        preset = $0
                        presetWasChosen = true
                    }
                )) {
                    ForEach(CatalogSetupPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .disabled(setup.isRunning)

                Text(preset.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let destination = setupDestination {
                    Text("Installs in \(NSString(string: destination).abbreviatingWithTildeInPath)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if !catalogDirectory.isEmpty, preset != .parallaxDistances {
                    Text("Choose a separate custom folder for each catalog set to keep its star catalog and blind index together.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Button(setup.installedPresets.contains(preset) ? "Verify or Repair Catalogs" : "Download and Install Catalogs") {
                        setup.install(preset)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(setup.isRunning)

                    if setup.isRunning {
                        Text("Setup continues if this window is closed.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                if setup.activePreset != .parallaxDistances, let progress = setup.progress {
                    CatalogDownloadProgressView(progress: progress, isRunning: setup.isRunning)
                }

                Text("Downloads are SHA-256 verified and safe to retry. Seiza keeps immutable verified catalog files in its cache and installs them with hard links when possible, avoiding a second copy and hash pass. Cross-filesystem installs fall back to a verified copy.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Offline parallax") {
                DistanceCatalogDownloadView(setup: setup, showsError: false)
            }

            if let message = selectionError ?? setup.errorMessage {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .padding(12)
        .frame(width: 700)
        .frame(minHeight: 500)
        .onAppear {
            setup.refreshStatus()
        }
        .onChange(of: setup.matchingPreset) { _, matching in
            // Start on the set that matches what is installed, until the user picks one.
            if let matching, !presetWasChosen, !setup.isRunning { preset = matching }
        }
    }

    /// The folder the selected package installs into, once the catalog root is known.
    private var setupDestination: String? {
        let root = catalogDirectory.isEmpty ? setup.status?.directory : catalogDirectory
        guard let root, !root.isEmpty else { return nil }
        return preset.destination(
            root: URL(fileURLWithPath: root, isDirectory: true),
            usesDefaultDirectory: catalogDirectory.isEmpty
        ).path
    }

    private var displayPath: String {
        let path = catalogDirectory.isEmpty ? setup.status?.directory : catalogDirectory
        guard let path else { return "Seiza default" }
        return NSString(string: path).abbreviatingWithTildeInPath
    }

    @ViewBuilder
    private func readinessLabel(
        ready: Bool,
        readyText: String,
        missingText: String
    ) -> some View {
        Label(
            ready ? readyText : missingText,
            systemImage: ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        )
        .foregroundStyle(ready ? .green : .orange)
    }

    private func chooseCatalogDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Catalog Directory"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try CatalogAccess.save(url)
                catalogDirectory = url.path
                selectionError = nil
                setup.clearError()
                setup.refreshStatus()
            } catch {
                selectionError = error.localizedDescription
            }
        }
    }
}

struct CatalogDownloadProgressView: View {
    let progress: CatalogSetupProgress
    let isRunning: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if progress.phase == .complete {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if isRunning {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(progress.message)
                    .fontWeight(.medium)
                Spacer()
                if progress.filesTotal > 0 {
                    Text("\(progress.filesCompleted) of \(progress.filesTotal) files")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            if let fraction = progress.fractionCompleted {
                ProgressView(value: fraction)
                HStack {
                    if let completed = progress.bytesCompleted,
                       let total = progress.bytesTotal {
                        Text("\(byteCount(completed)) of \(byteCount(total))")
                    }
                    Spacer()
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else if isRunning {
                ProgressView()
            }

            if progress.phase == .verifying {
                Label(
                    "Verifying SHA-256 integrity for cached catalog data.",
                    systemImage: "checkmark.shield"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            } else if progress.phase == .downloading,
                      let written = progress.writtenBytes,
                      let downloaded = progress.bytesCompleted,
                      written > downloaded {
                Text("Unpacked \(byteCount(written)) while downloading.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func byteCount(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(
            fromByteCount: Int64(clamping: bytes),
            countStyle: .file
        )
    }

}

struct DistanceCatalogDownloadView: View {
    @ObservedObject var setup: CatalogSetupController
    var magnitude: Double? = nil
    var showsError = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Offline distances").fontWeight(.medium)
            if let status = setup.distanceStatus {
                Label(status.stars.available ? "Stellar distances installed" : "Stellar distances not installed",
                      systemImage: status.stars.available ? "checkmark.circle.fill" : "arrow.down.circle")
                if let limit = status.stars.maxMagnitude, let count = status.stars.starCount {
                    Text("\(count.formatted()) stars · Gaia through magnitude \(limit, specifier: "%.1f")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Label(status.objects.available ? "Object distances installed" : "Object distances not installed",
                      systemImage: status.objects.available ? "checkmark.circle.fill" : "arrow.down.circle")
                ForEach([status.stars.error, status.objects.error].compactMap { $0 }, id: \.self) { error in
                    Text("Database needs repair: \(error)").font(.caption).foregroundStyle(.orange)
                }
                if let magnitude, status.stars.available, !status.covers(magnitude: magnitude) {
                    Text("This database is shallower than the selected Gaia limit. Lower the limit or enable online lookup for deeper distances.")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else {
                ProgressView("Checking installed distances…").controlSize(.small)
            }
            Button(setup.distanceStatus?.ready == true ? "Verify or Update Offline Distances" : "Download Offline Distances") {
                setup.install(.parallaxDistances)
            }.disabled(setup.isRunning || setup.isRefreshing)
            Text("Downloads stellar distances, object distances and the object catalogue from the Seiza mirror. Existing verified files are reused. Re-prepare the scene after installation to use them.")
                .font(.caption).foregroundStyle(.secondary)
            if setup.activePreset == .parallaxDistances, let progress = setup.progress {
                CatalogDownloadProgressView(progress: progress, isRunning: setup.isRunning)
                if setup.isRunning {
                    Text("Download continues if this window is closed.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if showsError, let error = setup.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
        }
    }
}
