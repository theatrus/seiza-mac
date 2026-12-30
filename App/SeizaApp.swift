import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct SeizaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Seiza Desktop") {
            WelcomeView(
                openPanel: {
                    appDelegate.openDocument(nil)
                },
                stackImages: { appDelegate.presentStandaloneStack() },
                startMosaic: { appDelegate.presentStandaloneStack(canvasMode: .expanded) },
                buildMasters: { CalibrationMasterWindowController.present() },
                openURLs: { urls in
                    appDelegate.open(urls)
                }
            )
            .frame(minWidth: 560, minHeight: 380)
            .onAppear {
                appDelegate.registerWelcomeWindow()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("Undo Stretch") {
                    appDelegate.undoImageEdit(nil)
                }
                .keyboardShortcut("z")

                Button("Redo Stretch") {
                    appDelegate.redoImageEdit(nil)
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appInfo) {
                Button("About Seiza Desktop") {
                    appDelegate.showAboutPanel(nil)
                }
                Divider()
                CheckForUpdatesView(controller: appDelegate.updateController)
            }
            CommandGroup(replacing: .newItem) {
                Button("Open…") {
                    appDelegate.openDocument(nil)
                }
                .keyboardShortcut("o")

                Button("Open Image List…") {
                    appDelegate.openImageList(nil)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Divider()

                Button("Stack Images…") { appDelegate.stackImages(nil) }

                Button("Build Calibration Masters…") { appDelegate.buildCalibrationMasters() }

                Button("Color Tools…") { ColorToolsWindowController.present() }

                Button("Live Stack…") {
                    appDelegate.openLiveStack(nil)
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            }
            CommandGroup(after: .saveItem) {
                Button("Export…") {
                    appDelegate.exportDocument(nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Parallax Video…") {
                    appDelegate.createParallaxVideo(nil)
                }
            }
            CommandGroup(after: .pasteboard) {
                Button("Copy Image") {
                    appDelegate.copyImage(nil)
                }
                .keyboardShortcut("c")

                Divider()

                Button("Copy Adjustments") {
                    appDelegate.copyImageAdjustments(nil)
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Button("Paste Adjustments") {
                    appDelegate.pasteImageAdjustments(nil)
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView(updateController: appDelegate.updateController)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    let updateController = UpdateController()
    private let collectionScanner: @Sendable ([URL]) async throws -> ImageCollection.Scan
    private let collectionAccessRequester: (([URL], NSWindow) async -> [URL])?
    private let collectionErrorPresenter: ((Error) -> Void)?

    override convenience init() {
        // Before UpdateController and any settings read preferences.
        SandboxMigration.runIfNeeded()
        self.init(collectionScanner: { try await ImageCollection.scanInBackground(from: $0) })
    }

    init(
        collectionScanner: @escaping @Sendable ([URL]) async throws -> ImageCollection.Scan,
        collectionAccessRequester: (([URL], NSWindow) async -> [URL])? = nil,
        collectionErrorPresenter: ((Error) -> Void)? = nil
    ) {
        self.collectionScanner = collectionScanner
        self.collectionAccessRequester = collectionAccessRequester
        self.collectionErrorPresenter = collectionErrorPresenter
        super.init()
    }

    private final class DocumentWindowSession {
        var controller: NSWindowController?
        var collectionTask: Task<Void, Never>?
        let exportCoordinator = ImageExportCoordinator()
        let editCoordinator = ImageEditCommandCoordinator()
        let processingClipboardCoordinator = ImageProcessingClipboardCoordinator()
        let stackCommandCoordinator = StackImagesCommandCoordinator()
        private var accessedURLs: [URL] = []

        init(accessURLs: [URL]) {
            access(accessURLs)
        }

        func access(_ accessURLs: [URL]) {
            for url in accessURLs where url.startAccessingSecurityScopedResource() {
                accessedURLs.append(url)
            }
        }

        deinit {
            collectionTask?.cancel()
            accessedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        }
    }

    private var documentWindows: [URL: DocumentWindowSession] = [:]
    private weak var welcomeWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.installMenuRouting()
        }
    }

    func registerWelcomeWindow() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let documentWindows = Set(
                self.documentWindows.values.compactMap { $0.controller?.window }
            )
            self.welcomeWindow = NSApp.windows.first {
                $0.title == "Seiza Desktop" && !documentWindows.contains($0)
            }
            if !self.documentWindows.isEmpty {
                self.closeWelcomeWindow()
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        open(urls)
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        open(filenames.map(URL.init(fileURLWithPath:)))
        sender.reply(toOpenOrPrint: .success)
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = UTType.seizaSupportedImages + [.folder, .plainText, .commaSeparatedText]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.title = "Open Images, Folder, or Image List"
        panel.message = "Choose images, folders, or TXT/CSV image lists."
        guard panel.runModal() == .OK else { return }
        open(panel.urls)
    }

    private func stackingSession(for window: NSWindow?) -> DocumentWindowSession? {
        guard let window,
              let session = documentWindows.values.first(where: { $0.controller?.window === window }),
              window.contentViewController is NSHostingController<ViewerView> else { return nil }
        return session
    }

    @objc func stackImages(_ sender: Any?) {
        if ImageStackWindowController.reactivateFocused() { return }
        if let window = activeDocumentSession?.controller?.window, stackingSession(for: window) != nil {
            stackImages(in: window)
        } else {
            presentStandaloneStack()
        }
    }

    func stackImages(in window: NSWindow) {
        stackingSession(for: window)?.stackCommandCoordinator.requestStack()
    }

    func presentStandaloneStack(canvasMode: StackCanvasMode = .fixed) {
        ImageStackWindowController.present(id: ImageStackWindowController.standaloneID,
            urls: [], sourceAccessURLs: [], canvasMode: canvasMode) { [weak self] result in
                guard let self else { return }
                let outputs = result.results.map(\.output)
                self.open(outputs, additionalAccessURLs: result.outputAccessURLs)
                // A replaced anchor or many missing lights must not go unsaid.
                if result.results.contains(where: { $0.mosaicWarning != nil }) {
                    self.presentStackSummary(result, in: outputs.first.flatMap { self.documentWindow(for: $0) })
                }
            }
    }

    func buildCalibrationMasters() {
        let viewer = (activeDocumentSession?.controller?.window?.contentViewController
            as? NSHostingController<ViewerView>)?.rootView
        CalibrationMasterWindowController.present(
            urls: viewer?.stackableURLs ?? [], accessURLs: viewer?.sourceAccessURLs ?? [])
    }

    @objc func openImageList(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .commaSeparatedText]
        panel.title = "Open Image List"
        panel.message = "Choose a TXT or CSV file containing image paths."
        guard panel.runModal() == .OK else { return }
        open(panel.urls)
    }

    @objc func exportDocument(_ sender: Any?) {
        if let video = ParallaxWindowController.activeSession { video.exportVideo(); return }
        guard let session = activeDocumentSession else {
            NSSound.beep()
            return
        }
        session.exportCoordinator.requestExport()
    }

    @objc func createParallaxVideo(_ sender: Any?) {
        guard let session = activeDocumentSession else { NSSound.beep(); return }
        session.exportCoordinator.requestParallax()
    }

    @objc func copyImage(_ sender: Any?) {
        guard let session = activeDocumentSession else {
            NSSound.beep()
            return
        }
        session.exportCoordinator.requestCopy()
    }

    @objc func copyImageAdjustments(_ sender: Any?) {
        guard let session = activeDocumentSession else {
            NSSound.beep()
            return
        }
        session.processingClipboardCoordinator.requestCopy()
    }

    @objc func undoImageEdit(_ sender: Any?) {
        if let video = ParallaxWindowController.activeSession { video.undo(); return }
        guard let session = activeDocumentSession, session.editCoordinator.canUndo else {
            NSSound.beep()
            return
        }
        session.editCoordinator.requestUndo()
    }

    @objc func redoImageEdit(_ sender: Any?) {
        if let video = ParallaxWindowController.activeSession { video.redo(); return }
        guard let session = activeDocumentSession, session.editCoordinator.canRedo else {
            NSSound.beep()
            return
        }
        session.editCoordinator.requestRedo()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(stackImages(_:)):
            return true
        case #selector(undoImageEdit(_:)):
            if let video = ParallaxWindowController.activeSession { return video.canUndo && !video.isBusy }
            return activeDocumentSession?.editCoordinator.canUndo == true
        case #selector(redoImageEdit(_:)):
            if let video = ParallaxWindowController.activeSession { return video.canRedo && !video.isBusy }
            return activeDocumentSession?.editCoordinator.canRedo == true
        default:
            return true
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        routeEditCommands(in: menu)
        routeStackCommand(in: menu)
    }

    func menuWillOpen(_ menu: NSMenu) {
        routeEditCommands(in: menu)
        routeStackCommand(in: menu)
    }

    @objc func pasteImageAdjustments(_ sender: Any?) {
        guard let session = activeDocumentSession else {
            NSSound.beep()
            return
        }
        session.processingClipboardCoordinator.requestPaste()
    }

    @objc func showAboutPanel(_ sender: Any?) {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        let credits = NSAttributedString(
            string: AboutDetails.seizaCoreDescription,
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraphStyle,
            ]
        )
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate(ignoringOtherApps: true)
    }

    func open(_ url: URL) {
        open([url])
    }

    func open(_ urls: [URL], additionalAccessURLs: [URL] = [], fileDocument: AIFileDocument? = nil) {
        let request = normalizedRoots(from: urls)
        guard let windowKey = request.roots.first else { return }

        if let existing = documentWindows[windowKey]?.controller {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            refreshEditCommandAvailability()
            closeWelcomeWindow()
            return
        }

        let session = DocumentWindowSession(accessURLs: request.accessURLs + additionalAccessURLs)
        observeEditAvailability(for: session)
        let window = NSWindow()
        let controller = NSWindowController(window: window)
        session.controller = controller
        documentWindows[windowKey] = session
        let directImages = directImageRoots(request.roots)
        if let directImages {
            installViewer(
                imageURLs: directImages,
                openedDirectory: directImages.count > 1,
                fileDocument: fileDocument,
                exportCoordinator: session.exportCoordinator,
                editCoordinator: session.editCoordinator,
                processingClipboardCoordinator: session.processingClipboardCoordinator,
                stackCommandCoordinator: session.stackCommandCoordinator,
                in: window
            )
        } else {
            installCollectionLoadingView(for: request.roots, in: window)
        }
        window.setContentSize(NSSize(width: 1120, height: 760))
        window.minSize = NSSize(width: 640, height: 420)
        window.styleMask.insert([.resizable, .titled, .closable, .miniaturizable])
        window.tabbingMode = fileDocument == nil ? .automatic : .disallowed
        window.titlebarSeparatorStyle = .none
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshEditCommandAvailability()
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let window else { return }
                self?.removeDocumentWindow(for: window)
            }
        }
        controller.showWindow(nil)
        DispatchQueue.main.async {
            window.titlebarSeparatorStyle = .none
        }
        closeWelcomeWindow()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        refreshEditCommandAvailability()

        guard directImages == nil else { return }
        let roots = request.roots
        session.collectionTask = Task { [weak self, weak session, weak window] in
            guard let self, let session, let window else { return }
            let scan: ImageCollection.Scan
            do {
                scan = try await self.scanCollection(from: roots, accessSession: session, in: window)
            } catch {
                guard !Task.isCancelled, self.documentWindows[windowKey] === session else { return }
                session.collectionTask = nil
                window.close()
                self.presentCollectionError(error)
                return
            }
            guard !Task.isCancelled,
                  self.documentWindows[windowKey] === session else { return }
            session.collectionTask = nil
            guard !scan.images.isEmpty else {
                window.close()
                self.presentNoSupportedImagesAlert(issues: scan.issues)
                return
            }
            self.installViewer(
                imageURLs: scan.images,
                openedDirectory: scan.includesDirectory || scan.includesList,
                directories: scan.directories,
                scanIssues: scan.issues,
                collectionName: scan.includesList ? roots.first?.lastPathComponent : nil,
                exportCoordinator: session.exportCoordinator,
                editCoordinator: session.editCoordinator,
                processingClipboardCoordinator: session.processingClipboardCoordinator,
                stackCommandCoordinator: session.stackCommandCoordinator,
                in: window
            )
        }
    }

    func replaceContents(
        of window: NSWindow,
        with urls: [URL],
        additionalAccessURLs: [URL] = []
    ) {
        let request = normalizedRoots(from: urls)
        guard let windowKey = request.roots.first else { return }

        if let existing = documentWindows[windowKey]?.controller,
           existing.window !== window {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }

        let replacement = DocumentWindowSession(
            accessURLs: request.accessURLs + additionalAccessURLs
        )
        observeEditAvailability(for: replacement)
        guard let current = documentWindows.first(where: {
            $0.value.controller?.window === window
        }), let controller = current.value.controller else {
            open(urls)
            return
        }

        if let directImages = directImageRoots(request.roots) {
            finishReplacingContents(
                currentKey: current.key,
                newKey: windowKey,
                session: replacement,
                controller: controller,
                imageURLs: directImages,
                openedDirectory: directImages.count > 1,
                window: window
            )
            return
        }

        let previousController = window.contentViewController
        let previousTitle = window.title
        installCollectionLoadingView(for: request.roots, in: window)
        let roots = request.roots
        let currentKey = current.key
        let currentSession = current.value
        currentSession.collectionTask?.cancel()
        currentSession.collectionTask = Task { [weak self, weak window, weak currentSession] in
            guard let self, let window, let currentSession else { return }
            let scan: ImageCollection.Scan
            do {
                scan = try await self.scanCollection(from: roots, accessSession: replacement, in: window)
            } catch {
                guard !Task.isCancelled, self.documentWindows[currentKey] === currentSession else { return }
                currentSession.collectionTask = nil
                window.contentViewController = previousController
                window.title = previousTitle
                self.presentCollectionError(error)
                return
            }
            guard !Task.isCancelled,
                  self.documentWindows[currentKey] === currentSession else { return }
            currentSession.collectionTask = nil
            guard !scan.images.isEmpty else {
                window.contentViewController = previousController
                window.title = previousTitle
                self.presentNoSupportedImagesAlert(issues: scan.issues)
                return
            }
            self.finishReplacingContents(
                currentKey: currentKey,
                newKey: windowKey,
                session: replacement,
                controller: controller,
                imageURLs: scan.images,
                openedDirectory: scan.includesDirectory || scan.includesList,
                directories: scan.directories,
                scanIssues: scan.issues,
                collectionName: scan.includesList ? roots.first?.lastPathComponent : nil,
                window: window
            )
        }
    }

    func documentWindow(for root: URL) -> NSWindow? {
        documentWindows[root.standardizedFileURL]?.controller?.window
    }

    private func scanCollection(
        from roots: [URL], accessSession: DocumentWindowSession, in window: NSWindow
    ) async throws -> ImageCollection.Scan {
        let scan = try await collectionScanner(roots)
        try Task.checkCancellation()
        let denied = scan.issues.filter(\.needsAccess).map(\.url)
        guard !denied.isEmpty else { return scan }
        let folders: [URL]
        if let collectionAccessRequester {
            folders = await collectionAccessRequester(denied, window)
        } else {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            panel.directoryURL = denied.first?.deletingLastPathComponent()
            panel.title = "Allow Access to Listed Images"
            panel.message = "Choose the folders containing the listed images, or a shared parent folder. Cancel to skip images Seiza cannot read."
            panel.prompt = "Allow Access"
            let response = await withTaskCancellationHandler {
                await panel.beginSheetModal(for: window)
            } onCancel: {
                Task { @MainActor in panel.cancel(nil) }
            }
            folders = response == .OK ? panel.urls : []
        }
        try Task.checkCancellation()
        guard !folders.isEmpty else { return scan }
        accessSession.access(folders)
        return try await collectionScanner(roots)
    }

    private func presentCollectionError(_ error: Error) {
        if let collectionErrorPresenter { collectionErrorPresenter(error); return }
        let alert = NSAlert()
        alert.messageText = "Could Not Open Image Collection"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.runModal()
    }

    private func installViewer(
        imageURLs: [URL],
        openedDirectory: Bool,
        directories: [URL] = [],
        scanIssues: [ImageCollection.ScanIssue] = [],
        collectionName: String? = nil,
        fileDocument: AIFileDocument? = nil,
        exportCoordinator: ImageExportCoordinator,
        editCoordinator: ImageEditCommandCoordinator,
        processingClipboardCoordinator: ImageProcessingClipboardCoordinator,
        stackCommandCoordinator: StackImagesCommandCoordinator,
        in window: NSWindow
    ) {
        let view = ViewerView(
            urls: imageURLs,
            directories: directories,
            scanIssues: scanIssues,
            collectionName: collectionName,
            showsImageBrowser: openedDirectory,
            exportCoordinator: exportCoordinator,
            editCoordinator: editCoordinator,
            processingClipboardCoordinator: processingClipboardCoordinator,
            stackCommandCoordinator: stackCommandCoordinator,
            fileDocument: fileDocument,
            onSelectionChange: { [weak window] selectedURL in
                window?.title = selectedURL.lastPathComponent
            },
            onFileTitle: { [weak window] title in window?.title = title },
            onOpenLayers: { [weak self, weak window] layers in
                guard let self, let window, !layers.isEmpty else { return }
                var point = CGPoint(x: window.frame.minX + 24, y: window.frame.maxY - 24)
                for layer in layers {
                    self.open([layer.url], additionalAccessURLs: [layer.original], fileDocument: layer)
                    if let side = self.documentWindow(for: layer.url) {
                        point = side.cascadeTopLeft(from: point)
                    }
                }
                window.makeKeyAndOrderFront(nil)
            },
            onDropURLs: { [weak self, weak window] urls in
                guard let window else { return }
                self?.replaceContents(of: window, with: urls)
            },
            onStackComplete: { [weak self, weak window] result in
                guard let self, let window else { return }
                self.replaceContents(
                    of: window,
                    with: result.results.map(\.output),
                    additionalAccessURLs: result.outputAccessURLs
                )
                let showsSummary = result.results.count > 1
                    || result.rejectedFrames > 0
                    || result.results.contains {
                        $0.snrAnalysis.points.count > 1 || $0.snrWarning != nil
                            || $0.transientNote != nil || $0.referenceNote != nil
                    }
                if showsSummary {
                    self.presentStackSummary(result, in: window)
                }
            }
        )
        if let hostingController = window.contentViewController
            as? NSHostingController<ViewerView> {
            hostingController.rootView = view
        } else {
            window.contentViewController = NSHostingController(rootView: view)
        }
        window.title = fileDocument?.title ?? view.initialImageURL.lastPathComponent
    }

    private func installCollectionLoadingView(for roots: [URL], in window: NSWindow) {
        let name = roots.first?.lastPathComponent ?? "Images"
        window.contentViewController = NSHostingController(
            rootView: ImageCollectionLoadingView(name: name)
        )
        window.title = "Loading \(name)…"
    }

    private func finishReplacingContents(
        currentKey: URL,
        newKey: URL,
        session: DocumentWindowSession,
        controller: NSWindowController,
        imageURLs: [URL],
        openedDirectory: Bool,
        directories: [URL] = [],
        scanIssues: [ImageCollection.ScanIssue] = [],
        collectionName: String? = nil,
        window: NSWindow
    ) {
        documentWindows[currentKey]?.collectionTask?.cancel()
        documentWindows.removeValue(forKey: currentKey)
        session.controller = controller
        documentWindows[newKey] = session
        installViewer(
            imageURLs: imageURLs,
            openedDirectory: openedDirectory,
            directories: directories,
            scanIssues: scanIssues,
            collectionName: collectionName,
            exportCoordinator: session.exportCoordinator,
            editCoordinator: session.editCoordinator,
            processingClipboardCoordinator: session.processingClipboardCoordinator,
            stackCommandCoordinator: session.stackCommandCoordinator,
            in: window
        )
        window.makeKeyAndOrderFront(nil)
        refreshEditCommandAvailability()
    }

    private func presentStackSummary(_ result: ImageStackBatchResult, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = result.results.count == 1 ? "Stack Complete" : "Stacks Complete"
        var lines = result.results.map { single in
            var line = "\(single.output.lastPathComponent): "
                + "\(single.acceptedFrames) accepted, \(single.rejectedFrames) rejected"
            if single.snrAnalysis.points.count > 1 {
                line += String(
                    format: " · noise %.2f× lower", single.snrAnalysis.noiseImprovement)
            }
            return line
        }
        let mosaicWarnings = result.results.compactMap { single in
            single.mosaicWarning.map {
                result.results.count == 1 ? $0 : "\(single.output.lastPathComponent): \($0)"
            }
        }
        lines.append(contentsOf: mosaicWarnings)
        lines.append(contentsOf: result.results.compactMap { single in
            single.mosaicDiagnostics == nil ? single.referenceNote : nil
        })
        let warnings = Set(result.results.compactMap(\.snrWarning))
        lines.append(contentsOf: warnings.sorted())
        for single in result.results {
            guard let note = single.transientNote else { continue }
            lines.append(result.results.count == 1
                ? note
                : "\(single.output.lastPathComponent): \(note)")
        }
        alert.informativeText = lines.joined(separator: "\n")
        alert.alertStyle = mosaicWarnings.isEmpty ? .informational : .warning
        alert.addButton(withTitle: "Done")
        let mosaics = result.results.filter { $0.mosaicDiagnostics != nil }
        if !mosaics.isEmpty {
            let accessory = ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(mosaics, id: \.output) { single in
                        if let diagnostics = single.mosaicDiagnostics {
                            MosaicCoverageView(diagnostics: diagnostics, canvasNote: single.referenceNote,
                                outputName: result.results.count > 1 ? single.output.lastPathComponent : nil)
                        }
                    }
                }
                .padding(.trailing, 12)
                .padding(.vertical, 2)
            }
            .frame(width: 420, height: min(390, max(180, (window?.screen?.visibleFrame.height ?? 800) - 300)))
            let hosting = NSHostingView(rootView: accessory)
            hosting.setFrameSize(hosting.fittingSize)
            alert.accessoryView = hosting
        } else if result.results.count == 1, let single = result.results.first,
           single.snrAnalysis.points.count > 1 {
            let analysis = single.snrAnalysis
            let accessory = VStack(alignment: .leading, spacing: 8) {
                StackSnrChartView(points: analysis.points)
                    .frame(width: 400, height: 210)
                Text(Self.describeStackSnr(analysis))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 400, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let hosting = NSHostingView(rootView: accessory)
            hosting.setFrameSize(hosting.fittingSize)
            alert.accessoryView = hosting
        }
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    static func describeStackSnr(_ analysis: StackSnrAnalysis) -> String {
        String(
            format: "Measured noise improved %.2f×; an ideal square-root stack at "
                + "this depth improves %.2f× (%.0f%% efficiency).",
            analysis.noiseImprovement,
            analysis.idealImprovement,
            analysis.efficiency * 100)
    }

    @objc func openLiveStack(_ sender: Any?) {
        LiveStackWindowController.present(
            initialFolder: activeDocumentRootDirectory()
        ) { [weak self] output in
            self?.open([output])
        }
    }

    private func activeDocumentRootDirectory() -> URL? {
        let candidateWindows = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
        for window in candidateWindows {
            guard let entry = documentWindows.first(where: {
                $0.value.controller?.window === window
            }) else { continue }
            let root = entry.key
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(
                atPath: root.path, isDirectory: &isDirectory)
            else { continue }
            return isDirectory.boolValue ? root : root.deletingLastPathComponent()
        }
        return nil
    }

    private var activeDocumentSession: DocumentWindowSession? {
        let candidateWindows = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
        for window in candidateWindows {
            if let session = documentWindows.values.first(where: {
                $0.controller?.window === window
            }) {
                return session
            }
        }
        return nil
    }

    private func observeEditAvailability(for session: DocumentWindowSession) {
        session.editCoordinator.availabilityDidChange = { [weak self, weak session] in
            guard let self, let session, self.isActive(session) else { return }
            self.refreshEditCommandAvailability()
        }
    }

    private func isActive(_ session: DocumentWindowSession) -> Bool {
        guard let documentWindow = session.controller?.window else { return false }
        if documentWindow.isKeyWindow || documentWindow.isMainWindow {
            return true
        }
        if let keyWindow = NSApp.keyWindow,
           keyWindow.parent === documentWindow || keyWindow.sheetParent === documentWindow {
            return true
        }
        let visibleSessions = documentWindows.values.filter {
            $0.controller?.window?.isVisible == true
        }
        return visibleSessions.count == 1 && visibleSessions[0] === session
    }

    private func refreshEditCommandAvailability() {
        installMenuRouting()
        NSApp.mainMenu?.item(withTitle: "Edit")?.submenu?.update()
    }

    private func installMenuRouting() {
        if let fileMenu = NSApp.mainMenu?.item(withTitle: "File")?.submenu {
            fileMenu.delegate = self
            routeStackCommand(in: fileMenu)
        }
        guard let editMenu = NSApp.mainMenu?.item(withTitle: "Edit")?.submenu else { return }
        editMenu.delegate = self
        routeEditCommands(in: editMenu)
    }

    private func routeStackCommand(in menu: NSMenu) {
        guard let item = menu.items.first(where: { $0.title == "Stack Images…" }) else { return }
        item.target = self
        item.action = #selector(stackImages(_:))
        item.isEnabled = true
    }

    private func routeEditCommands(in editMenu: NSMenu) {
        let video = ParallaxWindowController.activeSession
        if let undoItem = editMenu.items.first(where: { $0.title == "Undo Stretch" || $0.title == "Undo Video Edit" }) {
            undoItem.title = video == nil ? "Undo Stretch" : "Undo Video Edit"
            undoItem.target = self
            undoItem.action = #selector(undoImageEdit(_:))
            undoItem.keyEquivalent = "z"
            undoItem.keyEquivalentModifierMask = [.command]
            undoItem.isEnabled = video.map { $0.canUndo && !$0.isBusy } ?? (activeDocumentSession?.editCoordinator.canUndo == true)
        }
        if let redoItem = editMenu.items.first(where: { $0.title == "Redo Stretch" || $0.title == "Redo Video Edit" }) {
            redoItem.title = video == nil ? "Redo Stretch" : "Redo Video Edit"
            redoItem.target = self
            redoItem.action = #selector(redoImageEdit(_:))
            redoItem.keyEquivalent = "z"
            redoItem.keyEquivalentModifierMask = [.command, .shift]
            redoItem.isEnabled = video.map { $0.canRedo && !$0.isBusy } ?? (activeDocumentSession?.editCoordinator.canRedo == true)
        }
    }

    private func normalizedRoots(from urls: [URL]) -> (roots: [URL], accessURLs: [URL]) {
        var seenRoots = Set<URL>()
        var roots: [URL] = []
        var accessURLs: [URL] = []
        for url in urls {
            let canonicalURL = url.standardizedFileURL
            if seenRoots.insert(canonicalURL).inserted {
                roots.append(canonicalURL)
                accessURLs.append(url)
            }
        }
        return (roots, accessURLs)
    }

    private func directImageRoots(_ roots: [URL]) -> [URL]? {
        guard roots.allSatisfy({ !$0.hasDirectoryPath && ImageCollection.isSupportedImage($0) })
        else { return nil }
        return roots
    }

    private func removeDocumentWindow(for window: NSWindow) {
        if let entry = documentWindows.first(where: {
            $0.value.controller?.window === window
        }) {
            entry.value.collectionTask?.cancel()
            documentWindows.removeValue(forKey: entry.key)
        }
        refreshEditCommandAvailability()
    }

    private func presentNoSupportedImagesAlert(issues: [ImageCollection.ScanIssue] = []) {
        let alert = NSAlert()
        alert.messageText = "No Supported Images Found"
        alert.informativeText = "Choose images, a folder, or a TXT/CSV list containing existing FITS, XISF, JPEG, PNG, or TIFF images."
        if !issues.isEmpty {
            let details = issues.prefix(8).map { "\($0.url.path): \($0.message)" }.joined(separator: "\n\n")
            alert.informativeText += "\n\nSome files or folders could not be read:\n\n" + details
            if issues.count > 8 {
                alert.informativeText += "\n\nAnd \(issues.count - 8) more items."
            }
        }
        alert.alertStyle = .informational
        alert.runModal()
    }

    private func closeWelcomeWindow() {
        welcomeWindow?.close()
        welcomeWindow = nil
    }
}

private struct ImageCollectionLoadingView: View {
    let name: String

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("Reading \(name)…")
                .font(.headline)
        }
        .frame(minWidth: 560, minHeight: 380)
    }
}

enum AboutDetails {
    static var seizaCoreDescription: String {
        "Seiza Core \(SeizaCore.version)\nCommit \(SeizaCore.gitCommit)"
    }
}
