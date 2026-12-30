import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Sparkle
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Seiza

final class SeizaBuildInfoTests: XCTestCase {
    func testAboutDetailsReportTheLockedPackage() throws {
        let commit = SeizaCore.gitCommit
        let packageVersion = SeizaCore.packageVersion
        let checksum = SeizaCore.packageChecksum
        XCTAssertNotEqual(SeizaCore.version, "unknown")
        XCTAssertEqual(commit.count, 40)
        XCTAssertTrue(commit.allSatisfy(\.isHexDigit))
        let source = SeizaCore.packageSource

        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let lock = try String(
            contentsOf: repositoryRoot.appendingPathComponent("Cargo.lock"),
            encoding: .utf8
        )
        XCTAssertTrue(lock.contains("name = \"seiza-cabi\""))
        XCTAssertTrue(lock.contains("version = \"\(packageVersion)\""))
        XCTAssertTrue(lock.contains("source = \"\(source)\""))
        if source.hasPrefix("git+") {
            XCTAssertTrue(checksum.isEmpty)
            XCTAssertTrue(source.hasSuffix("rev=\(commit)#\(commit)"))
        } else {
            XCTAssertEqual(checksum.count, 64)
            XCTAssertTrue(checksum.allSatisfy(\.isHexDigit))
            XCTAssertTrue(lock.contains("checksum = \"\(checksum)\""))
        }
        let expected = "Seiza Core \(SeizaCore.version)\nCommit \(commit)"
        XCTAssertEqual(AboutDetails.seizaCoreDescription, expected)
    }
}

final class UpdateConfigurationTests: XCTestCase {
    func testSparkleUsesTheStableSignedReleaseFeed() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)

        XCTAssertEqual(info["SUFeedURL"] as? String, UpdateFeedSelection.primaryFeedURL)
        XCTAssertEqual(UpdateFeedSelection.primaryFeedURL, "https://updates.seiza.fyi/mac/appcast.xml")
        XCTAssertEqual(
            UpdateFeedSelection.fallbackFeedURL,
            "https://github.com/theatrus/seiza-mac/releases/latest/download/appcast.xml"
        )
        // Only a sandboxed app needs Sparkle's installer launcher service.
        XCTAssertNil(info["SUEnableInstallerLauncherService"])
        XCTAssertEqual(info["SURequireSignedFeed"] as? Bool, true)
        XCTAssertEqual(info["SUVerifyUpdateBeforeExtraction"] as? Bool, true)

        let publicKey = try XCTUnwrap(info["SUPublicEDKey"] as? String)
        XCTAssertEqual(publicKey, "Jk4K7QO9ohQbi455S888/lnSiqXB6a5sB4wEuEZjaQ0=")
    }

    func testSparkleFrameworkIsEmbedded() throws {
        let frameworksURL = try XCTUnwrap(Bundle.main.privateFrameworksURL)
        let sparkleURL = frameworksURL.appendingPathComponent("Sparkle.framework")
        let sparkleBundle = try XCTUnwrap(Bundle(url: sparkleURL))

        XCTAssertEqual(
            sparkleBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            "2.9.6"
        )
    }
}

final class SandboxMigrationTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "SandboxMigration-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private var paths: SandboxMigration.Paths {
        SandboxMigration.Paths(container: root.appendingPathComponent("Container/Data", isDirectory: true),
                               applicationSupport: root.appendingPathComponent("Support", isDirectory: true),
                               bundleIdentifier: "fyi.seiza.mac")
    }

    private func write(_ text: String, to relative: String, under base: URL) throws {
        let url = base.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ relative: String, under base: URL) -> String? {
        (try? Data(contentsOf: base.appendingPathComponent(relative))).map { String(decoding: $0, as: UTF8.self) }
    }

    func testMovesPreferencesAndSeizaFoldersOnce() throws {
        let preferences: [String: Any] = ["catalogDirectory": "/catalogs", "rcAstroExecutablePath": "/tools/rc-astro",
                                          "catalogBookmark": Data([1, 2, 3]), "useGpuForStacking": false]
        let plist = try PropertyListSerialization.data(fromPropertyList: preferences, format: .binary, options: 0)
        let preferencesURL = paths.container.appendingPathComponent("Library/Preferences/fyi.seiza.mac.plist")
        try FileManager.default.createDirectory(at: preferencesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try plist.write(to: preferencesURL)
        let oldSupport = paths.container.appendingPathComponent("Library/Application Support/Seiza", isDirectory: true)
        try write("master", to: "CalibrationMasters/lib/index.json", under: oldSupport)
        try write("session", to: "LiveStacks/night/session.json", under: oldSupport)
        let oldCore = paths.container.appendingPathComponent("Library/Application Support/fyi.Seiza.seiza", isDirectory: true)
        try write("stars", to: "catalogs/catalog.bin", under: oldCore)
        try write("weights", to: "Models/denoise.onnx", under: oldSupport)
        // Another product's folder outside the container must survive as is.
        let newSupport = paths.applicationSupport.appendingPathComponent("Seiza", isDirectory: true)
        try write("plugin", to: "Photoshop/plugin.txt", under: newSupport)
        let newCore = paths.applicationSupport.appendingPathComponent("fyi.Seiza.seiza", isDirectory: true)
        // A stale value from an earlier unsandboxed build loses to the container's.
        defaults.set("/stale", forKey: "catalogDirectory")
        defaults.set("kept", forKey: "onlyOutside")

        try SandboxMigration.run(paths: paths, defaults: defaults)

        XCTAssertEqual(defaults.string(forKey: "catalogDirectory"), "/catalogs")
        XCTAssertEqual(defaults.string(forKey: "rcAstroExecutablePath"), "/tools/rc-astro")
        XCTAssertEqual(defaults.data(forKey: "catalogBookmark"), Data([1, 2, 3]))
        XCTAssertEqual(defaults.object(forKey: "useGpuForStacking") as? Bool, false)
        XCTAssertEqual(defaults.string(forKey: "onlyOutside"), "kept")
        XCTAssertTrue(defaults.bool(forKey: SandboxMigration.doneKey))
        XCTAssertEqual(read("CalibrationMasters/lib/index.json", under: newSupport), "master")
        XCTAssertEqual(read("LiveStacks/night/session.json", under: newSupport), "session")
        XCTAssertEqual(read("Photoshop/plugin.txt", under: newSupport), "plugin")
        XCTAssertEqual(read("catalogs/catalog.bin", under: newCore), "stars")
        XCTAssertEqual(read("Models/denoise.onnx", under: newSupport), "weights")
        XCTAssertTrue(FileManager.default.fileExists(atPath: preferencesURL.path), "The container's preferences stay")
        // A link at each old path keeps paths saved while sandboxed working.
        let oldLiveStacks = oldSupport.appendingPathComponent("LiveStacks").path
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: oldLiveStacks),
                       newSupport.appendingPathComponent("LiveStacks").path)
        XCTAssertEqual(read("CalibrationMasters/lib/index.json", under: oldSupport), "master")

        // A second launch changes nothing, even if the container has changed.
        defaults.set("/chosen-later", forKey: "catalogDirectory")
        try SandboxMigration.run(paths: paths, defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "catalogDirectory"), "/chosen-later")
    }

    func testKeepsExistingFolderOutsideTheContainer() throws {
        // The command-line tool already installed catalogs outside the sandbox.
        let oldCore = paths.container.appendingPathComponent("Library/Application Support/fyi.Seiza.seiza", isDirectory: true)
        let newCore = paths.applicationSupport.appendingPathComponent("fyi.Seiza.seiza", isDirectory: true)
        try write("old", to: "catalogs/catalog.bin", under: oldCore)
        try write("new", to: "catalogs/catalog.bin", under: newCore)

        try SandboxMigration.run(paths: paths, defaults: defaults)

        XCTAssertEqual(read("catalogs/catalog.bin", under: newCore), "new")
        XCTAssertEqual(read("catalogs/catalog.bin", under: oldCore), "old", "Nothing is overwritten or lost")
        XCTAssertTrue(defaults.bool(forKey: SandboxMigration.doneKey))
    }

    func testRetryAfterFailedMoveKeepsSettingsChangedSince() throws {
        let preferences = try PropertyListSerialization.data(
            fromPropertyList: ["rcAstroExecutablePath": "/old/rc-astro"], format: .binary, options: 0)
        let preferencesURL = paths.container.appendingPathComponent("Library/Preferences/fyi.seiza.mac.plist")
        try FileManager.default.createDirectory(at: preferencesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try preferences.write(to: preferencesURL)
        let oldSupport = paths.container.appendingPathComponent("Library/Application Support/Seiza", isDirectory: true)
        try write("session", to: "LiveStacks/a.json", under: oldSupport)
        // A file where the Seiza folder should be makes every move fail.
        try write("not a folder", to: "Seiza", under: paths.applicationSupport)

        XCTAssertThrowsError(try SandboxMigration.run(paths: paths, defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "rcAstroExecutablePath"), "/old/rc-astro")
        XCTAssertFalse(defaults.bool(forKey: SandboxMigration.doneKey))
        XCTAssertEqual(read("LiveStacks/a.json", under: oldSupport), "session", "A failed move loses nothing")

        // The user picks a new command, then the obstacle goes away.
        defaults.set("/new/rc-astro", forKey: "rcAstroExecutablePath")
        try FileManager.default.removeItem(at: paths.applicationSupport.appendingPathComponent("Seiza"))
        try SandboxMigration.run(paths: paths, defaults: defaults)

        XCTAssertEqual(defaults.string(forKey: "rcAstroExecutablePath"), "/new/rc-astro")
        XCTAssertEqual(read("Seiza/LiveStacks/a.json", under: paths.applicationSupport), "session")
        XCTAssertTrue(defaults.bool(forKey: SandboxMigration.doneKey))
    }

    func testFinishesAMoveThatStoppedHalfway() throws {
        // The folder left the container but never got its final name.
        let staging = paths.applicationSupport.appendingPathComponent("Seiza/Models.moving-from-sandbox", isDirectory: true)
        try write("weights", to: "denoise.onnx", under: staging)
        let oldModels = paths.container.appendingPathComponent("Library/Application Support/Seiza/Models")
        try FileManager.default.createDirectory(at: oldModels.deletingLastPathComponent(), withIntermediateDirectories: true)

        try SandboxMigration.run(paths: paths, defaults: defaults)

        XCTAssertEqual(read("Seiza/Models/denoise.onnx", under: paths.applicationSupport), "weights")
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertEqual(read("denoise.onnx", under: oldModels), "weights", "The old path links to the new one")
    }

    func testFreshInstallWithNoContainerJustRecordsItRan() throws {
        try SandboxMigration.run(paths: paths, defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: SandboxMigration.doneKey))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.applicationSupport.path))
    }

    func testUnreadablePreferencesLeaveTheFlagUnsetToRetry() throws {
        try write("not a plist", to: "Library/Preferences/fyi.seiza.mac.plist", under: paths.container)
        XCTAssertThrowsError(try SandboxMigration.run(paths: paths, defaults: defaults))
        XCTAssertFalse(defaults.bool(forKey: SandboxMigration.doneKey))
    }
}

final class UpdateFeedSelectionTests: XCTestCase {
    private func sparkleError(_ code: Int) -> NSError {
        NSError(domain: UpdateFeedSelection.sparkleErrorDomain, code: code)
    }

    func testChecksStartFromOurFeed() {
        var selection = UpdateFeedSelection()
        XCTAssertEqual(selection.feedURLString(), UpdateFeedSelection.primaryFeedURL)
    }

    func testAScheduledFeedFailureRetriesOnceAgainstGitHub() {
        var selection = UpdateFeedSelection()
        for code in [1000, 1002] {
            _ = selection.feedURLString()
            XCTAssertTrue(selection.finishCycle(error: sparkleError(code)))
            XCTAssertEqual(selection.feedURLString(), UpdateFeedSelection.fallbackFeedURL)

            // The retry fails too: no third attempt, and the next check is ours again.
            XCTAssertFalse(selection.finishCycle(error: sparkleError(code)))
            XCTAssertEqual(selection.feedURLString(), UpdateFeedSelection.primaryFeedURL)
            XCTAssertFalse(selection.finishCycle(error: nil))
        }
    }

    func testNoUpdateAndInstallErrorsDoNotRetry() {
        var selection = UpdateFeedSelection()
        for code in [1001, 2001, 3001, 4007] {
            _ = selection.feedURLString()
            XCTAssertFalse(selection.finishCycle(error: sparkleError(code)))
        }
        _ = selection.feedURLString()
        XCTAssertFalse(
            selection.finishCycle(error: NSError(domain: NSURLErrorDomain, code: 1002))
        )
        XCTAssertEqual(selection.feedURLString(), UpdateFeedSelection.primaryFeedURL)
    }

    func testAUserCheckRetriesIfTheFeedFailsAfterTheProbe() {
        var selection = UpdateFeedSelection()
        _ = selection.feedURLString()
        XCTAssertTrue(selection.finishCycle(error: sparkleError(1002)))
        XCTAssertEqual(selection.feedURLString(), UpdateFeedSelection.fallbackFeedURL)
        XCTAssertFalse(selection.finishCycle(error: sparkleError(1002)))
        XCTAssertEqual(selection.feedURLString(), UpdateFeedSelection.primaryFeedURL)
    }

    func testAnUnreachableProbeSendsOneUserCheckToGitHub() {
        var selection = UpdateFeedSelection()
        selection.prepareUserCheck(primaryReachable: false)
        XCTAssertEqual(selection.feedURLString(), UpdateFeedSelection.fallbackFeedURL)
        XCTAssertFalse(selection.finishCycle(error: nil))
        XCTAssertEqual(selection.feedURLString(), UpdateFeedSelection.primaryFeedURL)

        selection.prepareUserCheck(primaryReachable: true)
        XCTAssertEqual(selection.feedURLString(), UpdateFeedSelection.primaryFeedURL)
    }
}

@MainActor
final class UpdateControllerTests: XCTestCase {
    private final class RecordingChecks: UpdateCheckRunning {
        var checks: [SPUUpdateCheck] = []
        func checkForUpdates() { checks.append(.updates) }
        func checkForUpdatesInBackground() { checks.append(.updatesInBackground) }
        func checkForUpdateInformation() { checks.append(.updateInformation) }
    }

    func testFeedFailureStartsFallbackBeforeSparkleReschedulesAndPreservesCheckKind() {
        for kind in [SPUUpdateCheck.updates, .updatesInBackground, .updateInformation] {
            let controller = UpdateController(startingUpdater: false)
            let checks = RecordingChecks()
            let error = NSError(domain: SUSparkleErrorDomain, code: 1000)
            // Sparkle reads the feed during configuration and again for GET.
            for _ in 0..<2 {
                XCTAssertEqual(controller.feedURLString(for: controller.updater), UpdateFeedSelection.primaryFeedURL)
            }
            controller.finishUpdateCycle(kind, error: error, checking: checks)
            // Sparkle starts its scheduling probe after this callback returns.
            // A deferred retry would run while that probe owns the session.
            XCTAssertEqual(checks.checks, [kind])
            for _ in 0..<2 {
                XCTAssertEqual(controller.feedURLString(for: controller.updater), UpdateFeedSelection.fallbackFeedURL)
            }
            controller.finishUpdateCycle(kind, error: error, checking: checks)
            XCTAssertEqual(checks.checks, [kind], "A failed fallback must not create a retry loop")
            XCTAssertEqual(controller.feedURLString(for: controller.updater), UpdateFeedSelection.primaryFeedURL)
        }
    }

    func testNoUpdateOrArchiveValidationFailureDoesNotStartAnotherCheck() {
        let controller = UpdateController(startingUpdater: false)
        let checks = RecordingChecks()
        for code in [1001, 3001, 3002] {
            _ = controller.feedURLString(for: controller.updater)
            controller.finishUpdateCycle(
                .updates, error: NSError(domain: SUSparkleErrorDomain, code: code), checking: checks
            )
        }
        XCTAssertTrue(checks.checks.isEmpty)
    }
}

private final class UpdateProbeURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "feed-probe.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard request.httpMethod == "HEAD", request.timeoutInterval == 5,
              request.cachePolicy == .reloadIgnoringLocalCacheData else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let url = request.url!
        if url.lastPathComponent == "timeout" {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let response: URLResponse
        if url.lastPathComponent == "non-http" {
            response = URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
        } else {
            response = HTTPURLResponse(
                url: url, statusCode: Int(url.lastPathComponent)!, httpVersion: "HTTP/1.1", headerFields: nil
            )!
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class UpdateFeedProbeTests: XCTestCase {
    func testProbeRequiresAnUncachedHeadWithAFiveSecondTimeoutAndHTTP200() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpdateProbeURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        for (path, expected) in [("200", true), ("503", false), ("404", false), ("timeout", false), ("non-http", false)] {
            let reachable = await UpdateController.feedIsReachable("https://feed-probe.invalid/\(path)", session: session)
            XCTAssertEqual(reachable, expected, path)
        }
        let invalid = await UpdateController.feedIsReachable("https://[", session: session)
        XCTAssertFalse(invalid)
    }
}

final class ImageCollectionTests: XCTestCase {
    func testMixedDirectoryFiltersAndNaturallySortsSupportedImages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for name in [
            "frame10.fits", "frame2.FIT", "integration.XISF", "preview.jpg",
            "notes.txt", ".hidden.png",
        ] {
            XCTAssertTrue(FileManager.default.createFile(
                atPath: directory.appendingPathComponent(name).path,
                contents: Data()
            ))
        }
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("nested.png", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("nested.fits", isDirectory: true),
            withIntermediateDirectories: true
        )

        let names = try ImageCollection.collect(from: [directory]).map(\.lastPathComponent)
        XCTAssertEqual(
            names,
            ["frame2.FIT", "frame10.fits", "integration.XISF", "preview.jpg"]
        )
    }

    func testSupportedExtensionMatchingIsCaseInsensitive() {
        XCTAssertTrue(ImageCollection.isSupportedImage(URL(fileURLWithPath: "/tmp/a.FTS")))
        XCTAssertTrue(ImageCollection.isSupportedImage(URL(fileURLWithPath: "/tmp/a.XISF")))
        XCTAssertTrue(ImageCollection.isSupportedImage(URL(fileURLWithPath: "/tmp/a.TIFF")))
        XCTAssertFalse(ImageCollection.isSupportedImage(URL(fileURLWithPath: "/tmp/a.svg")))
    }

    func testDirectoryScanIncludesNestedImagesAndDeduplicatesOverlappingRoots() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let relativePaths = [
            "frame10.fits", "lights/Ha/frame2.FIT", "lights/OIII/frame2.FIT",
            "lights/nested.fits/preview.XISF", "notes.txt", "lights/.hidden.png",
            ".hidden/frame.png", "capture.app/Contents/preview.png",
        ]
        for path in relativePaths {
            let url = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data()))
        }
        // Directory links must not cause loops or import another copy of the tree.
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("lights/loop"), withDestinationURL: directory)

        let scan = try ImageCollection.scan(from: [
            directory, directory.appendingPathComponent("lights/Ha"),
            directory.appendingPathComponent("frame10.fits"),
        ])

        XCTAssertTrue(scan.includesDirectory)
        XCTAssertEqual(scan.directories.count, 2)
        XCTAssertEqual(scan.images, [
            "lights/Ha/frame2.FIT", "lights/OIII/frame2.FIT", "frame10.fits",
            "lights/nested.fits/preview.XISF",
        ].map { directory.appendingPathComponent($0).standardizedFileURL })
    }

    func testFileTypesRecognizeSupportedAliasesAndCase() {
        let aliases: [(ImageFileType, [String])] = [
            (.fits, ["fits", "FIT", "fts"]), (.xisf, ["XISF"]),
            (.jpeg, ["jpg", "JPEG", "jfif"]), (.png, ["PNG"]),
            (.tiff, ["tif", "TIFF"]),
        ]
        for (type, extensions) in aliases {
            for ext in extensions {
                let url = URL(fileURLWithPath: "/captures/frame.\(ext)")
                XCTAssertEqual(ImageFileType.detect(in: url), type)
                XCTAssertTrue(ImageCollection.isSupportedImage(url))
            }
        }
        XCTAssertNil(ImageFileType.detect(in: URL(fileURLWithPath: "/captures/frame.svg")))
    }

    func testDirectoryScanIncludesFileSymlinksButDoesNotFollowDirectoryLinks() throws {
        let root = try makeScanDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let external = try makeScanDirectory()
        defer { try? FileManager.default.removeItem(at: external) }
        let target = external.appendingPathComponent("original.fits")
        try Data().write(to: target)
        let linkedImage = root.appendingPathComponent("linked.FIT")
        try FileManager.default.createSymbolicLink(at: linkedImage, withDestinationURL: target)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("directory.fits"), withDestinationURL: external)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("loop"), withDestinationURL: root)

        let scan = try ImageCollection.scan(from: [root])

        XCTAssertEqual(scan.images, [linkedImage.standardizedFileURL])
        XCTAssertTrue(scan.issues.isEmpty)
        XCTAssertEqual(try ImageCollection.scan(from: [linkedImage]).images, scan.images)
    }

    func testFinderAliasesResolveTargetsAndDeduplicateWithoutTraversingFolders() throws {
        let root = try makeScanDirectory()
        let external = try makeScanDirectory()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: external) }
        let image = external.appendingPathComponent("original.fits")
        try Data().write(to: image)
        let alias = root.appendingPathComponent("Image alias")
        try URL.writeBookmarkData(image.bookmarkData(options: [.suitableForBookmarkFile], includingResourceValuesForKeys: nil, relativeTo: nil), to: alias)
        let folderAlias = root.appendingPathComponent("Folder alias")
        try URL.writeBookmarkData(external.bookmarkData(options: [.suitableForBookmarkFile], includingResourceValuesForKeys: nil, relativeTo: nil), to: folderAlias)
        let scan = try ImageCollection.scan(from: [root, image])
        XCTAssertEqual(scan.images, [image.standardizedFileURL])
        XCTAssertTrue(scan.issues.isEmpty)
        XCTAssertEqual(try ImageCollection.scan(from: [alias]).images, [image.standardizedFileURL])
    }

    func testDirectoryScanReportsBrokenImageLinksWithoutLosingReadableImages() throws {
        let root = try makeScanDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appendingPathComponent("readable.png")
        try Data().write(to: image)
        let broken = root.appendingPathComponent("broken.fits")
        try FileManager.default.createSymbolicLink(
            at: broken, withDestinationURL: root.appendingPathComponent("missing.fits"))

        let scan = try ImageCollection.scan(from: [root])

        XCTAssertEqual(scan.images, [image.standardizedFileURL])
        XCTAssertEqual(scan.issues.map { $0.url.path }, [broken.path])
        XCTAssertFalse(try XCTUnwrap(scan.issues.first).message.isEmpty)
    }

    func testDirectoryScanReportsUnreadableSubfoldersAndKeepsReadableImages() throws {
        let root = try makeScanDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appendingPathComponent("readable.fits")
        try Data().write(to: image)
        let restricted = root.appendingPathComponent("restricted", isDirectory: true)
        try FileManager.default.createDirectory(at: restricted, withIntermediateDirectories: true)
        try Data().write(to: restricted.appendingPathComponent("hidden.fits"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restricted.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restricted.path)
        }

        let scan = try ImageCollection.scan(from: [root, restricted])

        XCTAssertEqual(scan.images, [image.standardizedFileURL])
        XCTAssertEqual(scan.issues.map { $0.url.path }, [restricted.resolvingSymlinksInPath().path])
        XCTAssertFalse(try XCTUnwrap(scan.issues.first).message.isEmpty)
    }

    func testUnreadableRootReportsAnIssueEvenWhenNoImagesCanBeRead() throws {
        let root = try makeScanDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("hidden.fits"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }

        let scan = try ImageCollection.scan(from: [root])

        XCTAssertTrue(scan.images.isEmpty)
        XCTAssertTrue(scan.includesDirectory)
        XCTAssertEqual(scan.issues.map { $0.url.path }, [root.path])
    }

    func testAlreadyCanceledBackgroundScanDoesNotStartDiscovery() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ImageCollection.scanInBackground(from: []) { _ in
                XCTFail("An already canceled scan must not start filesystem discovery")
                return ImageCollection.Scan(images: [], directories: [], issues: [])
            }
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testCancelingBackgroundScanCancelsWorkerAndDiscardsItsResult() async throws {
        let started = expectation(description: "Worker started")
        let proceed = DispatchSemaphore(value: 0)
        let task = Task {
            try await ImageCollection.scanInBackground(from: []) { _ in
                started.fulfill()
                proceed.wait()
                XCTAssertTrue(Task.isCancelled)
                // Even a scanner that returns after cancellation must not publish results.
                return ImageCollection.Scan(images: [], directories: [], issues: [])
            }
        }
        defer { task.cancel(); proceed.signal() }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        proceed.signal()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation instead of a partial result")
        } catch is CancellationError {}
    }

    private func makeScanDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.resolvingSymlinksInPath()
    }

    func testPathGroupingKeepsRepeatedFilenamesDistinctAndNaturallyOrdersFolders() {
        let root = URL(fileURLWithPath: "/captures/night", isDirectory: true)
        let urls = [
            "session10/lights/frame1.fits", "session2/lights/frame10.fits",
            "session2/lights/frame1.fits", "frame0.fits",
        ].map { root.appendingPathComponent($0) }
        let collection = ImageBrowserCollection(urls: urls, directories: [root])

        let groups = collection.groups(for: .path)

        XCTAssertEqual(groups.map(\.title), ["night", "session2/lights", "session10/lights"])
        XCTAssertEqual(groups.map(\.imageIndices), [[3], [2, 1], [0]])
        XCTAssertEqual(Set(groups.map(\.id)).count, 3)
        XCTAssertEqual(collection.groups(for: .none).flatMap(\.imageIndices), [0, 1, 2, 3])
    }

    func testFileTypeGroupingCombinesAliasesAndPreservesEveryImageIndex() {
        let urls = [
            "Night10/frame2.FTS", "Night2/frame10.FIT", "Night2/frame2.fits",
            "frame.JPEG", "frame.jpg", "frame.jfif", "frame.PNG",
            "frame10.TIF", "frame2.tiff", "frame.XISF",
        ].map { URL(fileURLWithPath: "/captures/\($0)") }
        let collection = ImageBrowserCollection(urls: urls)

        let groups = collection.groups(for: .fileType)

        XCTAssertEqual(groups.map(\.title), ["FITS", "JPEG", "PNG", "TIFF", "XISF"])
        XCTAssertEqual(groups.map(\.imageIndices), [[2, 0, 1], [5, 3, 4], [6], [8, 7], [9]])
        XCTAssertEqual(groups.flatMap(\.imageIndices).sorted(), Array(urls.indices))
        XCTAssertEqual(Set(groups.map(\.id)).count, groups.count)
        XCTAssertEqual(collection.parentPaths[0], "Night10")
        XCTAssertEqual(collection.parentPaths[2], "Night2")
        XCTAssertEqual(collection.groups(for: .path).flatMap(\.imageIndices).sorted(), Array(urls.indices))
    }

    func testPathGroupingRetainsOpenedRootEvenWhenAllImagesAreDeeplyNested() {
        let root = URL(fileURLWithPath: "/captures/night", isDirectory: true)
        let collection = ImageBrowserCollection(
            urls: [root.appendingPathComponent("lights/Ha/frame.fits")], directories: [root])

        XCTAssertEqual(collection.groups(for: .path).map(\.title), ["lights/Ha"])
        XCTAssertEqual(collection.parentPaths, ["lights/Ha"])
    }

    func testPathGroupingDisambiguatesMultipleRootsAndUsesPathComponentBoundaries() {
        let roots = ["/captures/session", "/archive/session"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        let collection = ImageBrowserCollection(
            urls: [
                roots[0].appendingPathComponent("lights/frame.fits"),
                roots[1].appendingPathComponent("lights/frame.fits"),
                URL(fileURLWithPath: "/captures/session-other/frame.fits"),
            ], directories: roots)

        XCTAssertEqual(collection.parentPaths, [
            "/captures/session/lights", "/archive/session/lights", "/captures/session-other",
        ])
        XCTAssertEqual(Set(collection.groups(for: .path).map(\.id)).count, 3)
    }

    func testBrowserFilterGroupingUsesFilenameFiltersAndPreservesEveryImageIndex() {
        let urls = [
            "Ha/frame_OIII_10.fits", "OIII/frame_Ha_2.fits", "Ha/frame_OIII_2.fits",
            "preview.png", "frame_filter_Clear_1.fits", "frame_filter_CLEAR_2.fits",
        ].map { URL(fileURLWithPath: "/captures/\($0)") }
        let collection = ImageBrowserCollection(urls: urls)

        let groups = collection.groups(for: .filter)

        XCTAssertEqual(groups.map(\.title), ["Clear", "H-alpha", "OIII", "Other"])
        XCTAssertEqual(groups.map(\.imageIndices), [[4, 5], [1], [2, 0], [3]])
        XCTAssertEqual(groups.flatMap(\.imageIndices).sorted(), Array(urls.indices))
        XCTAssertEqual(Set(groups.map(\.id)).count, groups.count)
    }

    func testDirectImageGroupingUsesCommonParentAndHandlesEmptyCollections() {
        let collection = ImageBrowserCollection(urls: [
            URL(fileURLWithPath: "/captures/night/frame.fits"),
            URL(fileURLWithPath: "/captures/night/lights/frame.fits"),
        ])

        XCTAssertEqual(collection.parentPaths, ["night", "lights"])
        for grouping in ImageBrowserGrouping.allCases {
            XCTAssertTrue(ImageBrowserCollection(urls: []).groups(for: grouping)
                .flatMap(\.imageIndices).isEmpty)
        }
    }

    func testStackableImagesAreLimitedToLinearAstronomyFormats() {
        XCTAssertTrue(ImageCollection.isStackableImage(URL(fileURLWithPath: "/tmp/a.FITS")))
        XCTAssertTrue(ImageCollection.isStackableImage(URL(fileURLWithPath: "/tmp/a.fit")))
        XCTAssertTrue(ImageCollection.isStackableImage(URL(fileURLWithPath: "/tmp/a.XISF")))
        XCTAssertFalse(ImageCollection.isStackableImage(URL(fileURLWithPath: "/tmp/a.png")))
        XCTAssertFalse(ImageCollection.isStackableImage(URL(fileURLWithPath: "/tmp/a.tiff")))
    }

    func testFilenameFilterDetectionUsesDelimitedAstronomyNames() {
        let cases: [(String, ImageFilenameFilter)] = [
            ("M31_L_001.fits", .luminance),
            ("NGC7000-H-alpha-300s.fits", .hydrogenAlpha),
            ("veil_OIII_42.xisf", .oxygenIII),
            ("soul-S2-003.fits", .sulfurII),
            ("soul_S_004.fits", .sulfurII),
            ("target_Hbeta_001.fits", .hydrogenBeta),
            ("target_R_001.fits", .red),
            ("target_C_001.fits", .named("C")),
            ("target_filter_Clear_001.fits", .named("Clear")),
        ]
        for (name, expected) in cases {
            XCTAssertEqual(
                ImageFilenameFilter.detect(in: URL(fileURLWithPath: "/tmp/\(name)")),
                expected
            )
        }
        XCTAssertNil(ImageFilenameFilter.detect(in: URL(fileURLWithPath: "/tmp/SH2-240.fits")))
        XCTAssertNil(ImageFilenameFilter.detect(in: URL(fileURLWithPath: "/tmp/Orion.fits")))
    }

    func testStackGroupingSplitsDetectedFiltersAndKeepsDirectoryOrder() {
        let urls = [
            "target_Ha_001.fits", "target_OIII_001.fits", "target_Ha_002.fits",
            "target_OIII_002.fits", "target_001.fits", "target_002.fits",
        ].map { URL(fileURLWithPath: "/tmp/\($0)") }

        let groups = ImageStackGrouping.groups(for: urls, splitByFilter: true)

        XCTAssertEqual(groups.map(\.title), ["H-alpha", "OIII", "Other"])
        XCTAssertEqual(groups.map { $0.inputs.count }, [2, 2, 2])
        XCTAssertEqual(groups[0].inputs.map(\.lastPathComponent), [
            "target_Ha_001.fits", "target_Ha_002.fits",
        ])
        XCTAssertEqual(
            ImageStackGrouping.groups(for: urls, splitByFilter: false).map(\.inputs.count),
            [6]
        )
    }

    func testStackGroupingUsesOneOutputWithoutMultipleDetectedFilters() {
        let urls = [
            "target_Ha_001.fits", "target_Ha_002.fits", "target_001.fits",
        ].map { URL(fileURLWithPath: "/tmp/\($0)") }

        XCTAssertFalse(ImageStackGrouping.hasMultipleDetectedFilters(in: urls))
        XCTAssertEqual(
            ImageStackGrouping.groups(for: urls, splitByFilter: true).map(\.inputs.count),
            [3]
        )
    }

    func testStackGroupingKeepsAnUnknownFilterName() {
        let urls = [
            "target_C_001.fits", "target_C_002.fits",
            "target_Ha_001.fits", "target_Ha_002.fits",
        ].map { URL(fileURLWithPath: "/tmp/\($0)") }

        let groups = ImageStackGrouping.groups(for: urls, splitByFilter: true)

        XCTAssertEqual(groups.map(\.title), ["C", "H-alpha"])
        XCTAssertEqual(groups.map(\.filenameSuffix), ["C", "Ha"])
    }
}

final class ImageStackOptionsTests: XCTestCase {
    func testNewDefaultsPreserveRecipeBytes() throws {
        let expected = #"{"acceptance":{"maximum_registration_rms_pixels":2,"minimum_overlap_fraction":0.6},"normalization":{"mode":"global"},"registration":{"maximum_drift_fraction":0.15,"maximum_drift_pixels":256},"rejection":{"mode":"delta-sigma","options":{"high_sigma":3,"low_sigma":3,"minimum_sigma":1e-06,"warmup_samples":5}}}"#
        XCTAssertEqual(String(decoding: try ImageStackOptions().jsonData, as: UTF8.self), expected)
        XCTAssertFalse(LiveStackRunConfiguration(
            watchFolder: "/tmp", sessionRootDirectory: URL(fileURLWithPath: "/tmp/sessions"))
            .choosesReferenceAutomatically)
    }

    func testAdvancedOptionsEncodeCoreNames() throws {
        var options = ImageStackOptions()
        options.registrationModel = .quadratic
        options.normalization = .localBackground
        options.weighting = .inverseNoiseVariance
        options.minimumWeight = 0.1
        options.maximumWeight = 10
        options.interpolation = .lanczos3
        options.demosaic = .mhc
        options.cfaIntegration = .bayerDrizzle
        options.suppressesHotPixels = true
        let data = try options.jsonData
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((object["registration"] as? [String: Any])?["model"] as? String, "quadratic")
        XCTAssertEqual((object["normalization"] as? [String: Any])?["mode"] as? String, "local-background")
        XCTAssertEqual((object["weighting"] as? [String: Any])?["minimum_weight"] as? Double, 0.1)
        XCTAssertEqual((object["weighting"] as? [String: Any])?["maximum_weight"] as? Double, 10)
        XCTAssertEqual((object["cosmetic"] as? [String: Any])?["low_sigma"] as? Double, 16)
        XCTAssertEqual(object["interpolation"] as? String, "lanczos3")
        XCTAssertEqual(object["demosaic"] as? String, "mhc")
        XCTAssertEqual(object["cfa_integration"] as? String, "bayer_drizzle")
        let snapshot = options
        options.registrationModel = .affine
        XCTAssertNotEqual(try options.jsonData, data)
        XCTAssertEqual(try snapshot.jsonData, data)
    }

    func testNativeFloatBoundsAndConditionalValidation() throws {
        for invalid in [Double.nan, .infinity, 0, -1, 1e100, 1e-100] {
            var options = ImageStackOptions()
            options.weighting = .inverseNoiseVariance
            options.minimumWeight = invalid
            XCTAssertNotNil(options.validationMessage)
            XCTAssertThrowsError(try options.jsonData)
            options = ImageStackOptions()
            options.suppressesHotPixels = true
            options.cosmeticHighSigma = invalid
            XCTAssertNotNil(options.validationMessage)
        }
        var options = ImageStackOptions()
        options.normalization = .localBackground
        options.localTileSize = 1
        XCTAssertNotNil(options.validationMessage)
        options.normalization = .global
        options.minimumWeight = .nan
        options.cosmeticHighSigma = .infinity
        XCTAssertNil(options.validationMessage)
        XCTAssertNoThrow(try options.jsonData)
    }

    func testReferenceResponseRejectsMismatchedPathsAndScores() throws {
        let valid = #"{"schemaVersion":1,"referenceIndex":0,"referencePath":"/one.fits","scores":[{"stars":12,"medianStarArea":2,"background":10,"backgroundVariation":1,"score":20}]}"#
        let selection = try JSONDecoder().decode(StackReferenceSelection.self, from: Data(valid.utf8))
        XCTAssertNoThrow(try selection.validate(paths: ["/one.fits"]))
        XCTAssertThrowsError(try selection.validate(paths: ["/other.fits"]))
        XCTAssertThrowsError(try selection.validate(paths: []))
        let invalid = valid.replacingOccurrences(of: "\"score\":20", with: "\"score\":0")
        XCTAssertThrowsError(try JSONDecoder().decode(StackReferenceSelection.self,
            from: Data(invalid.utf8)).validate(paths: ["/one.fits"]))
    }

    func testDefaultOptionsMatchSharedCABIShape() throws {
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: ImageStackOptions().jsonData) as? [String: Any]
        )
        let registration = try XCTUnwrap(object["registration"] as? [String: Any])
        let normalization = try XCTUnwrap(object["normalization"] as? [String: Any])
        let rejection = try XCTUnwrap(object["rejection"] as? [String: Any])
        let rejectionOptions = try XCTUnwrap(rejection["options"] as? [String: Any])
        let acceptance = try XCTUnwrap(object["acceptance"] as? [String: Any])

        XCTAssertEqual(normalization["mode"] as? String, "global")
        XCTAssertEqual(rejection["mode"] as? String, "delta-sigma")
        XCTAssertEqual(rejectionOptions["low_sigma"] as? Double, 3)
        XCTAssertEqual(rejectionOptions["high_sigma"] as? Double, 3)
        XCTAssertEqual(rejectionOptions["warmup_samples"] as? Int, 5)
        XCTAssertEqual(registration["maximum_drift_pixels"] as? Double, 256)
        XCTAssertEqual(registration["maximum_drift_fraction"] as? Double, 0.15)
        XCTAssertEqual(acceptance["maximum_registration_rms_pixels"] as? Double, 2)
        XCTAssertEqual(acceptance["minimum_overlap_fraction"] as? Double, 0.6)
    }

    func testLocalNormalizationAndNoRejectionEncodeTaggedModes() throws {
        var options = ImageStackOptions()
        options.normalization = .local
        options.localTileSize = 128
        options.rejection = .none

        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: options.jsonData) as? [String: Any]
        )
        let normalization = try XCTUnwrap(object["normalization"] as? [String: Any])
        let normalizationOptions = try XCTUnwrap(normalization["options"] as? [String: Any])
        let rejection = try XCTUnwrap(object["rejection"] as? [String: Any])

        XCTAssertEqual(normalization["mode"] as? String, "local")
        XCTAssertEqual(normalizationOptions["tile_size"] as? Int, 128)
        XCTAssertEqual(rejection["mode"] as? String, "none")
        XCTAssertNil(rejection["options"])
    }

    func testTransientRemovalLeavesTheNativeOptionsUnchanged() throws {
        XCTAssertTrue(ImageStackOptions().removesTransients)
        var on = ImageStackOptions()
        on.removesTransients = true
        var off = ImageStackOptions()
        off.removesTransients = false
        // Live checkpoints resume only when this JSON matches, so the
        // setting must not appear in it.
        XCTAssertEqual(try on.jsonData, try off.jsonData)
        let text = String(decoding: try on.jsonData, as: UTF8.self)
        XCTAssertFalse(text.lowercased().contains("transient"))
    }

    func testReintegrationSigmasFollowTheRejectionMode() {
        var options = ImageStackOptions()
        options.sigmaLow = 2.5
        options.sigmaHigh = 4
        XCTAssertEqual(options.reintegrationSigmas.low, 2.5)
        XCTAssertEqual(options.reintegrationSigmas.high, 4)
        options.rejection = .none
        XCTAssertEqual(options.reintegrationSigmas.low, 0)
        XCTAssertEqual(options.reintegrationSigmas.high, 0)
    }

    func testRemovingTransientsProgressUsesItsOwnFraction() {
        let step = LiveStackReintegrationProgress(pass: 1, index: 2, count: 40)
        XCTAssertEqual(step.message, "Removing transients: pass 2 of 3, frame 3 of 40")
        XCTAssertEqual(step.fractionCompleted, 42.0 / 120.0, accuracy: 1e-12)
        let progress = ImageStackProgress(
            phase: .removingTransients,
            message: step.message,
            completedFrames: 40,
            totalFrames: 40,
            acceptedFrames: 40,
            rejectedFrames: 0,
            phaseFraction: step.fractionCompleted)
        XCTAssertEqual(progress.fractionCompleted ?? -1, 42.0 / 120.0, accuracy: 1e-12)
    }
}

final class ViewportMathTests: XCTestCase {
    func testPanTracksMouseMotionAndClampsToCanvas() {
        let canvas = CGSize(width: 1_200, height: 900)
        let viewport = CGSize(width: 400, height: 300)

        XCTAssertEqual(
            ViewportMath.pannedOrigin(
                from: CGPoint(x: 300, y: 250),
                translation: CGSize(width: 80, height: -40),
                canvasSize: canvas,
                viewportSize: viewport
            ),
            CGPoint(x: 220, y: 290)
        )
        XCTAssertEqual(
            ViewportMath.pannedOrigin(
                from: .zero,
                translation: CGSize(width: 80, height: 40),
                canvasSize: canvas,
                viewportSize: viewport
            ),
            .zero
        )
    }

    func testWheelZoomDirectionAndStepAreBounded() {
        XCTAssertGreaterThan(ViewportMath.wheelZoomFactor(deltaY: 1), 1)
        XCTAssertLessThan(ViewportMath.wheelZoomFactor(deltaY: -1), 1)
        XCTAssertEqual(
            ViewportMath.wheelZoomFactor(deltaY: 100),
            ViewportMath.wheelZoomFactor(deltaY: 4)
        )
    }
}

final class ImageHeaderToolsTests: XCTestCase {
    func testHeadersFilterByKeyOrValueAndCopyInDisplayOrder() {
        let headers: [String: JSONValue] = [
            "OBJECT": .string("North America Nebula"),
            "FILTER": .string("H-alpha"),
            "EXPTIME": .number(300),
        ]

        XCTAssertEqual(
            ImageHeaderTools.entries(from: headers, matching: "").map(\.key),
            ["EXPTIME", "FILTER", "OBJECT"]
        )
        XCTAssertEqual(
            ImageHeaderTools.entries(from: headers, matching: "filter"),
            [ImageHeaderEntry(key: "FILTER", value: "H-alpha")]
        )

        let valueMatch = ImageHeaderTools.entries(from: headers, matching: "nebula")
        XCTAssertEqual(
            valueMatch,
            [ImageHeaderEntry(key: "OBJECT", value: "North America Nebula")]
        )
        XCTAssertEqual(
            ImageHeaderTools.copyText(for: valueMatch),
            "OBJECT = North America Nebula"
        )
    }
}

final class WCSFileWriterTests: XCTestCase {
    func testWritesHeaderOnlyFITSWCSWithSIPCards() throws {
        let wcs = WCSResult(
            crval: [123.456, -22.5],
            crpix: [99, 49],
            cd: [[-0.001, 0.0002], [0.0001, 0.001]],
            sip: SIPResult(
                order: 2,
                a: [1e-6, 2e-6, 3e-6],
                b: [4e-6, 5e-6, 6e-6],
                ap: [1e-7, 2e-7, 3e-7, 4e-7, 5e-7, 6e-7],
                bp: [7e-7, 8e-7, 9e-7, 1e-6, 2e-6, 3e-6]
            )
        )

        let data = try WCSFileWriter.data(for: wcs)
        XCTAssertEqual(data.count, 5_760)
        XCTAssertEqual(data.count % 2_880, 0)
        XCTAssertEqual(cardValue("SIMPLE", in: data), "T")
        XCTAssertEqual(cardValue("NAXIS", in: data), "0")
        XCTAssertEqual(cardValue("CTYPE1", in: data), "'RA---TAN-SIP'")
        XCTAssertEqual(cardValue("CTYPE2", in: data), "'DEC--TAN-SIP'")
        XCTAssertEqual(cardValue("CRPIX1", in: data), "1.0000000000000E+02")
        XCTAssertEqual(cardValue("CRPIX2", in: data), "5.0000000000000E+01")
        XCTAssertEqual(cardValue("A_ORDER", in: data), "2")
        XCTAssertEqual(cardValue("A_0_2", in: data), "1.0000000000000E-06")
        XCTAssertEqual(cardValue("A_2_0", in: data), "3.0000000000000E-06")
        XCTAssertEqual(cardValue("AP_0_0", in: data), "1.0000000000000E-07")
        XCTAssertEqual(cardValue("BP_2_0", in: data), "3.0000000000000E-06")
        XCTAssertTrue(containsCard("END", in: data))
    }

    func testRejectsIncompleteWCSAndSuggestsSidecarName() {
        let invalid = WCSResult(
            crval: [10],
            crpix: [20, 30],
            cd: [[1, 0], [0, 1]],
            sip: nil
        )

        XCTAssertThrowsError(try WCSFileWriter.data(for: invalid))
        XCTAssertEqual(
            WCSFileWriter.suggestedFilename(
                for: URL(fileURLWithPath: "/images/frame.001.xisf")
            ),
            "frame.001.wcs"
        )
    }

    private func cardValue(_ keyword: String, in data: Data) -> String? {
        guard let header = String(data: data, encoding: .ascii) else { return nil }
        for offset in stride(from: 0, to: header.count, by: 80) {
            let start = header.index(header.startIndex, offsetBy: offset)
            let end = header.index(start, offsetBy: 80)
            let card = String(header[start..<end])
            if card.prefix(8).trimmingCharacters(in: .whitespaces) == keyword {
                return card.dropFirst(10).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private func containsCard(_ keyword: String, in data: Data) -> Bool {
        guard let header = String(data: data, encoding: .ascii) else { return false }
        return stride(from: 0, to: header.count, by: 80).contains { offset in
            let start = header.index(header.startIndex, offsetBy: offset)
            let end = header.index(start, offsetBy: 80)
            return header[start..<end].prefix(8).trimmingCharacters(in: .whitespaces) == keyword
        }
    }
}

final class DocumentRegistrationTests: XCTestCase {
    func testAstronomyRegistrationsUseDedicatedDocumentIcon() throws {
        let documentTypes = try XCTUnwrap(
            Bundle.main.infoDictionary?["CFBundleDocumentTypes"]
                as? [[String: Any]]
        )
        let fitsType = try XCTUnwrap(documentTypes.first { declaration in
            let contentTypes = declaration["LSItemContentTypes"] as? [String]
            return contentTypes?.contains("fyi.seiza.fits") == true
        })
        let xisfType = try XCTUnwrap(documentTypes.first { declaration in
            let contentTypes = declaration["LSItemContentTypes"] as? [String]
            return contentTypes?.contains("fyi.seiza.xisf") == true
        })
        let imageType = try XCTUnwrap(documentTypes.first { declaration in
            let contentTypes = declaration["LSItemContentTypes"] as? [String]
            return contentTypes?.contains("public.jpeg") == true
        })

        XCTAssertEqual(fitsType["CFBundleTypeIconFile"] as? String, "FITSFile")
        XCTAssertEqual(xisfType["CFBundleTypeIconFile"] as? String, "FITSFile")
        XCTAssertNil(imageType["CFBundleTypeIconFile"])
        XCTAssertNotNil(Bundle.main.url(forResource: "FITSFile", withExtension: "icns"))
    }

    func testQuickLookExtensionDeclaresFinderAstronomyPreviewSupport() throws {
        let plugInsURL = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let extensionURL = plugInsURL.appendingPathComponent("SeizaQuickLook.appex")
        let extensionBundle = try XCTUnwrap(Bundle(url: extensionURL))
        let extensionInfo = try XCTUnwrap(
            extensionBundle.infoDictionary?["NSExtension"] as? [String: Any]
        )
        let attributes = try XCTUnwrap(
            extensionInfo["NSExtensionAttributes"] as? [String: Any]
        )

        XCTAssertEqual(
            extensionInfo["NSExtensionPointIdentifier"] as? String,
            "com.apple.quicklook.preview"
        )
        XCTAssertEqual(attributes["QLIsDataBasedPreview"] as? Bool, false)
        XCTAssertEqual(attributes["QLSupportsSearchableItems"] as? Bool, false)
        XCTAssertEqual(
            attributes["QLSupportedContentTypes"] as? [String],
            ["fyi.seiza.fits", "fyi.seiza.xisf"]
        )
        XCTAssertEqual(
            extensionInfo["NSExtensionPrincipalClass"] as? String,
            "SeizaQuickLook.PreviewViewController"
        )
    }

    func testThumbnailExtensionDeclaresFinderAstronomyThumbnailSupport() throws {
        let plugInsURL = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let extensionURL = plugInsURL.appendingPathComponent("SeizaThumbnail.appex")
        let extensionBundle = try XCTUnwrap(Bundle(url: extensionURL))
        let extensionInfo = try XCTUnwrap(
            extensionBundle.infoDictionary?["NSExtension"] as? [String: Any]
        )
        let attributes = try XCTUnwrap(
            extensionInfo["NSExtensionAttributes"] as? [String: Any]
        )

        XCTAssertEqual(extensionBundle.bundleIdentifier, "fyi.seiza.mac.thumbnail")
        XCTAssertEqual(
            extensionInfo["NSExtensionPointIdentifier"] as? String,
            "com.apple.quicklook.thumbnail"
        )
        XCTAssertEqual(attributes["QLThumbnailMinimumDimension"] as? Int, 0)
        XCTAssertEqual(
            attributes["QLSupportedContentTypes"] as? [String],
            ["fyi.seiza.fits", "fyi.seiza.xisf"]
        )
        XCTAssertEqual(
            extensionInfo["NSExtensionPrincipalClass"] as? String,
            "SeizaThumbnail.ThumbnailProvider"
        )
    }
}

final class SolveLabelLayoutTests: XCTestCase {
    func testGridTextReservesSpaceAndEdgeLabelsMoveToTheOtherSide() {
        let layout = SolveLabelLayout(viewport: CGRect(x: 100, y: 40, width: 320, height: 200))
        let size = CGSize(width: 65, height: 14)
        XCTAssertNotNil(layout.placeLabel(size: size, at: CGPoint(x: 160, y: 57)))
        XCTAssertNil(layout.placeLabel(size: size, at: CGPoint(x: 202, y: 68)))
        XCTAssertEqual(layout.placeLabel(size: size, at: CGPoint(x: 410, y: 140), alternateTrailingX: 380),
                       CGPoint(x: 315, y: 140))
        XCTAssertFalse(layout.reserveMarker(at: CGPoint(x: 345, y: 150)))
        XCTAssertFalse(layout.reserveMarker(at: CGPoint(x: 99, y: 150)))
    }

    func testDenseMosaicShowsMoreLabelsAsDisplaySeparationIncreases() {
        let width: CGFloat = 21_790, height: CGFloat = 29_265
        let size = CGSize(width: 72, height: 12)
        func countLabels(scale: CGFloat) -> Int {
            let layout = SolveLabelLayout(viewport: CGRect(x: 0, y: 0, width: width * scale, height: height * scale))
            var count = 0
            for row in 0..<53 {
                for column in 0..<60 {
                    let x = (CGFloat(column) + 0.5) * width * scale / 60
                    let y = (CGFloat(row) + 0.5) * height * scale / 53
                    if layout.reserveMarker(at: CGPoint(x: x, y: y)),
                       layout.placeLabel(size: size, at: CGPoint(x: x + 11, y: y - 6), alternateTrailingX: x - 11) != nil {
                        count += 1
                    }
                }
            }
            return count
        }
        let fit = countLabels(scale: 0.026)
        let intermediate = countLabels(scale: 0.125)
        XCTAssertGreaterThan(fit, 0)
        XCTAssertLessThan(fit, intermediate)
        XCTAssertLessThan(intermediate, 3_180)
        XCTAssertEqual(countLabels(scale: 1), 3_180)
    }

    func testRankingUsesProminenceThenSizeAndKeepsExactTiesStable() throws {
        func object(_ name: String, commonName: String = "", prominence: Double? = nil, radius: Double) throws -> SolveObjectPoint {
            var json: [String: Any] = ["name": name, "commonName": commonName, "kind": "galaxy", "source": "test",
                                      "x": 0, "y": 0, "semiMajorPixels": radius, "semiMinorPixels": radius, "outlines": []]
            if let prominence { json["prominence"] = prominence }
            return try JSONDecoder().decode(SolveObjectPoint.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let objects = try [object("first", prominence: 0.9, radius: 5), object("faint", radius: 100),
                           object("named", commonName: "Named Object", radius: 1),
                           object("second", prominence: 0.9, radius: 5), object("large", prominence: 0.9, radius: 10)]
        XCTAssertEqual(SolveLabelLayout.ranked(objects).map(\.name), ["large", "first", "second", "named", "faint"])
    }
}

final class ImageSamplingTests: XCTestCase {
    func testReductionUsesPhysicalPixels() {
        let source = CGSize(width: 4000, height: 2000)
        XCTAssertTrue(ImageSampling.needsFiltering(
            bitmapSize: source, sourceSize: source,
            drawingSize: CGSize(width: 1000, height: 500), displayScale: 2
        ))
        XCTAssertFalse(ImageSampling.needsFiltering(
            bitmapSize: source, sourceSize: source,
            drawingSize: CGSize(width: 2000, height: 1000), displayScale: 2
        ))
        XCTAssertFalse(ImageSampling.needsFiltering(
            bitmapSize: source, sourceSize: source,
            drawingSize: source, displayScale: 2
        ))
    }

    func testEnlargedResponsivePreviewStaysFiltered() {
        XCTAssertTrue(ImageSampling.needsFiltering(
            bitmapSize: CGSize(width: 2048, height: 1024),
            sourceSize: CGSize(width: 8000, height: 4000),
            drawingSize: CGSize(width: 4000, height: 2000), displayScale: 2
        ))
    }

    func testEitherShrinkingAxisNeedsFiltering() {
        XCTAssertTrue(ImageSampling.needsFiltering(
            bitmapSize: CGSize(width: 100, height: 100),
            sourceSize: CGSize(width: 100, height: 100),
            drawingSize: CGSize(width: 200, height: 50), displayScale: 1
        ))
    }

    func testDisplayImagesAllowInterpolation() throws {
        let image = try XCTUnwrap(SeizaCore.makeRGBA8Image(
            data: Data([100, 100, 100, 255]), width: 1, height: 1
        ))
        XCTAssertTrue(image.shouldInterpolate)
        let unfiltered = try XCTUnwrap(SeizaCore.makeRGBA8Image(
            data: Data([100, 100, 100, 255]), width: 1, height: 1,
            shouldInterpolate: false
        ))
        XCTAssertFalse(unfiltered.shouldInterpolate)
    }

    func testFullResolutionMosaicCanDrawAndSampleItsLastPixel() throws {
        let width = 21_790
        let height = 29_265
        let length = width * height * 4
        XCTAssertGreaterThan(length, Int(Int32.max))
        // The mapping reserves the same address range as the mosaic while only
        // committing the trailing page used by this test.
        guard let pixels = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
              pixels != MAP_FAILED else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOMEM) }
        pixels.storeBytes(of: UInt8(255), toByteOffset: length - 4, as: UInt8.self)
        pixels.storeBytes(of: UInt8(255), toByteOffset: length - 1, as: UInt8.self)
        guard let provider = CGDataProvider(dataInfo: nil, data: pixels, size: length, releaseData: { _, data, bytes in
            _ = munmap(UnsafeMutableRawPointer(mutating: data), bytes)
        }) else {
            _ = munmap(pixels, length)
            return XCTFail("Could not create a provider for the mosaic.")
        }
        let mosaic = try XCTUnwrap(SeizaCore.makeRGBA8Image(provider: provider, byteCount: length, width: width, height: height))
        XCTAssertEqual(mosaic.width, width)
        XCTAssertEqual(mosaic.height, height)
        let sample = try XCTUnwrap(ImagePixelSampler.normalizedLuminance(image: mosaic, x: width - 1, y: height - 1, radius: 0))
        XCTAssertEqual(sample, 0.2126, accuracy: 0.0001)
    }

    func testNativeThumbnailReductionAveragesFineNoise() throws {
        let pixels = (0..<64 * 64).flatMap { index -> [UInt8] in
            let value: UInt8 = (index / 64 + index % 64) % 2 == 0 ? 0 : 255
            return [value, value, value, 255]
        }
        let image = try XCTUnwrap(SeizaCore.makeRGBA8Image(
            data: Data(pixels), width: 64, height: 64
        ))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ThumbnailLayout.draw(image, in: context)
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 1..<7 {
            for x in 1..<7 {
                let value = Int(bytes[(y * 8 + x) * 4])
                XCTAssertLessThan(abs(value - 128), 8)
            }
        }
    }
}

final class ThumbnailLayoutTests: XCTestCase {
    func testAspectFitRectTracksTheCurrentPreviewBounds() {
        let wideImage = CGSize(width: 4_000, height: 2_000)
        let landscapePreview = ThumbnailLayout.aspectFitRect(
            imageSize: wideImage,
            in: CGRect(x: 0, y: 0, width: 1_200, height: 900)
        )
        let portraitPreview = ThumbnailLayout.aspectFitRect(
            imageSize: wideImage,
            in: CGRect(x: 0, y: 0, width: 400, height: 800)
        )

        XCTAssertEqual(
            landscapePreview,
            CGRect(x: 0, y: 150, width: 1_200, height: 600)
        )
        XCTAssertEqual(
            portraitPreview,
            CGRect(x: 0, y: 300, width: 400, height: 200)
        )
    }

    func testContextSizePreservesImageAspectRatio() {
        let size = ThumbnailLayout.contextSize(
            imageSize: CGSize(width: 3_000, height: 2_000),
            minimumSize: CGSize(width: 64, height: 64),
            maximumSize: CGSize(width: 512, height: 512)
        )

        XCTAssertEqual(size.width, 512, accuracy: 0.001)
        XCTAssertEqual(size.height, 512 * 2 / 3, accuracy: 0.001)
    }

    func testContextSizeHonorsMinimumSize() {
        let size = ThumbnailLayout.contextSize(
            imageSize: CGSize(width: 4_000, height: 100),
            minimumSize: CGSize(width: 128, height: 128),
            maximumSize: CGSize(width: 512, height: 512)
        )

        XCTAssertEqual(size.width, 512, accuracy: 0.001)
        XCTAssertEqual(size.height, 128, accuracy: 0.001)
    }

    func testDrawingFillsTheRetinaPixelContext() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let sourceContext = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 2,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        sourceContext.setFillColor(
            CGColor(red: 1, green: 0, blue: 0, alpha: 1)
        )
        sourceContext.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
        let image = try XCTUnwrap(sourceContext.makeImage())

        let destinationContext = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 8,
                height: 4,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        ThumbnailLayout.draw(image, in: destinationContext)

        let pixels = try XCTUnwrap(destinationContext.data)
            .assumingMemoryBound(to: UInt8.self)
        for y in 0..<destinationContext.height {
            for x in 0..<destinationContext.width {
                let alphaOffset = y * destinationContext.bytesPerRow + x * 4 + 3
                XCTAssertEqual(pixels[alphaOffset], 255)
            }
        }
    }
}

final class DisplayHistogramTests: XCTestCase {
    func testHistogramRequiresCompleteEightBitChannels() {
        let valid = [UInt64](repeating: 1, count: ImageHistogram.binCount)
        XCTAssertTrue(
            ImageHistogram(
                red: valid,
                green: valid,
                blue: valid,
                lowerBound: 0,
                upperBound: 255
            ).isValid
        )
        XCTAssertFalse(
            ImageHistogram(
                red: Array(valid.dropLast()),
                green: valid,
                blue: valid,
                lowerBound: 0,
                upperBound: 255
            ).isValid
        )
    }

    func testPlotScaleUsesPopulatedInteriorBinsInsteadOfClippedEndpoints() {
        var bins = [UInt64](repeating: 0, count: ImageHistogram.binCount)
        bins[0] = 1_000_000
        for index in 1...100 {
            bins[index] = UInt64(index)
        }

        let ceiling = HistogramPlotScale.ceiling(for: [bins])

        XCTAssertGreaterThanOrEqual(ceiling, 90)
        XCTAssertLessThanOrEqual(ceiling, 100)
        XCTAssertEqual(
            HistogramPlotScale.normalizedHeight(
                count: UInt64(ceiling / 2),
                ceiling: ceiling
            ),
            0.5,
            accuracy: 0.02
        )
        XCTAssertEqual(
            HistogramPlotScale.normalizedHeight(
                count: 1_000_000,
                ceiling: ceiling
            ),
            1
        )
    }

    func testPlotScaleFallsBackToEndpointBinsForFullyClippedImages() {
        var bins = [UInt64](repeating: 0, count: ImageHistogram.binCount)
        bins[255] = 42

        XCTAssertEqual(HistogramPlotScale.ceiling(for: [bins]), 42)
    }
}

final class ImageExportTests: XCTestCase {
    func testWritesPNGJPEGAndTIFFAtSourceDimensions() throws {
        let image = try makeTestImage()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for format in ImageExportFormat.allCases {
            let url = directory.appendingPathComponent("export.\(format.fileExtension)")
            try ImageFileWriter.write(image, to: url, format: format)

            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, format.contentType.identifier)
            let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(decoded.width, 2)
            XCTAssertEqual(decoded.height, 2)
        }
    }

    func testWritesSixteenBitPNGAndTIFFWithoutDownconversion() throws {
        let image = try makeTestImage16()
        let overlay = try makeTestImage()
        let composited = try ImageFileWriter.compositing(overlay, over: image)
        XCTAssertEqual(composited.bitsPerComponent, 16)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for (name, candidate) in [("plain", image), ("overlays", composited)] {
            for format in [ImageExportFormat.png, .tiff] {
                let url = directory.appendingPathComponent(
                    "\(name)-16.\(format.fileExtension)"
                )
                try ImageFileWriter.write(candidate, to: url, format: format)

                let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
                let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                XCTAssertEqual(decoded.bitsPerComponent, 16, "\(name) \(format.title)")
                XCTAssertEqual(decoded.width, 2)
                XCTAssertEqual(decoded.height, 2)
            }
        }
    }

    func testCopiesFullResolutionImageToMacPasteboard() throws {
        let image = try makeTestImage()
        let pasteboard = NSPasteboard(name: .init("fyi.seiza.tests.\(UUID().uuidString)"))

        try ImageClipboard.copy(image, to: pasteboard)

        let png = try XCTUnwrap(pasteboard.data(forType: .png))
        XCTAssertNotNil(pasteboard.data(forType: .tiff))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, image.width)
        XCTAssertEqual(decoded.height, image.height)
    }

    func testJPEGOnlyOffersEightBitExport() {
        XCTAssertEqual(ImageExportFormat.jpeg.supportedBitDepths, [.eight])
        XCTAssertEqual(ImageExportFormat.png.supportedBitDepths, [.sixteen, .eight])
        XCTAssertEqual(ImageExportFormat.tiff.supportedBitDepths, [.sixteen, .eight])
    }

    @MainActor
    func testChangingToJPEGForcesEightBitExport() {
        let options = ImageExportOptions(overlaysAvailable: false)
        XCTAssertEqual(options.bitDepth, .sixteen)
        options.format = .jpeg
        XCTAssertEqual(options.bitDepth, .eight)
    }

    func testPixelSamplerReturnsDisplayedLuminance() throws {
        let image = try makeTestImage()
        XCTAssertEqual(
            try XCTUnwrap(ImagePixelSampler.normalizedLuminance(
                image: image,
                x: 0,
                y: 0,
                radius: 0
            )),
            0.2126,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            try XCTUnwrap(ImagePixelSampler.normalizedLuminance(
                image: image,
                x: 1,
                y: 1,
                radius: 0
            )),
            1,
            accuracy: 0.0001
        )
    }

    private func makeTestImage() throws -> CGImage {
        let pixels: [UInt8] = [
            255, 0, 0, 255,
            0, 255, 0, 255,
            0, 0, 255, 255,
            255, 255, 255, 255,
        ]
        let provider = try XCTUnwrap(
            CGDataProvider(data: Data(pixels) as CFData)
        )
        return try XCTUnwrap(
            CGImage(
                width: 2,
                height: 2,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: 8,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(
                    rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                ),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        )
    }

    private func makeTestImage16() throws -> CGImage {
        let samples: [UInt16] = [
            1, 256, 32_768, 65_535,
            257, 16_384, 50_000, 65_535,
            2, 30_000, 60_000, 65_535,
            123, 32_767, 65_534, 65_535,
        ]
        let data = samples.withUnsafeBytes { Data($0) }
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        var bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
        #if _endian(little)
        bitmapInfo.insert(.byteOrder16Little)
        #else
        bitmapInfo.insert(.byteOrder16Big)
        #endif
        return try XCTUnwrap(
            CGImage(
                width: 2,
                height: 2,
                bitsPerComponent: 16,
                bitsPerPixel: 64,
                bytesPerRow: 16,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        )
    }
}

final class RenderBoundaryTests: XCTestCase {
    func testSyntheticFITSStackRunsThroughSwiftBoundaryAndWritesResult() throws {
        let width = 160
        let height = 128
        let values = stackingStarField(width: width, height: height)
        let first = try writeSyntheticFITS(width: width, height: height, values: values)
        let second = try writeSyntheticFITS(width: width, height: height, values: values)
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString)-stack.fits")
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
            try? FileManager.default.removeItem(at: output)
        }

        var options = ImageStackOptions()
        options.normalization = .none
        options.rejection = .none
        let result = try ImageStackEngine.stack(
            request: ImageStackRequest(
                inputs: [first, second],
                output: output,
                options: options,
                calibration: ImageStackCalibration()
            ),
            cancellation: ImageStackCancellation(),
            progress: { _ in }
        )

        XCTAssertEqual(result.acceptedFrames, 2)
        XCTAssertEqual(result.rejectedFrames, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        let rendered = try SeizaCore.render(url: output, maxDimension: 4_096)
        XCTAssertEqual(rendered.image.width, width)
        XCTAssertEqual(rendered.image.height, height)
    }

    func testSyntheticFilteredBatchWritesOneStackPerGroup() throws {
        let width = 160
        let height = 128
        let values = stackingStarField(width: width, height: height)
        let inputs = try (0..<4).map { _ in
            try writeSyntheticFITS(width: width, height: height, values: values)
        }
        let outputs = (0..<2).map { index in
            FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString)-\(index)-stack.fits")
        }
        let outputAccessURL = FileManager.default.temporaryDirectory
        defer {
            (inputs + outputs).forEach { try? FileManager.default.removeItem(at: $0) }
        }

        var options = ImageStackOptions()
        options.normalization = .none
        options.rejection = .none
        let filters: [ImageFilenameFilter] = [.hydrogenAlpha, .oxygenIII]
        let jobs = (0..<2).map { index in
            let groupInputs = Array(inputs[(index * 2)..<(index * 2 + 2)])
            let group = ImageStackGroup(
                id: filters[index].id,
                filter: filters[index],
                inputs: groupInputs
            )
            return ImageStackJob(
                group: group,
                request: ImageStackRequest(
                    inputs: groupInputs,
                    output: outputs[index],
                    outputAccessURL: outputAccessURL,
                    options: options,
                    calibration: ImageStackCalibration()
                )
            )
        }

        let result = try ImageStackBatchEngine.stack(
            request: ImageStackBatchRequest(jobs: jobs),
            cancellation: ImageStackCancellation(),
            progress: { _ in }
        )

        XCTAssertEqual(result.results.count, 2)
        XCTAssertEqual(result.acceptedFrames, 4)
        XCTAssertEqual(result.rejectedFrames, 0)
        XCTAssertEqual(result.outputAccessURLs, [outputAccessURL])
        XCTAssertTrue(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testSyntheticFITSRendersThroughSwiftBoundaryWithHistogram() throws {
        var fits = Data()
        for value in [
            "SIMPLE  =                    T",
            "BITPIX  =                   16",
            "NAXIS   =                    2",
            "NAXIS1  =                    2",
            "NAXIS2  =                    2",
            "BZERO   =                32768",
            "END",
        ] {
            let card = value.padding(toLength: 80, withPad: " ", startingAt: 0)
            fits.append(try XCTUnwrap(card.data(using: .ascii)))
        }
        fits.append(Data(repeating: 0x20, count: 2_880 - fits.count))
        for value in [Int16(0), 100, 1_000, 20_000] {
            var bigEndian = value.bigEndian
            withUnsafeBytes(of: &bigEndian) { fits.append(contentsOf: $0) }
        }
        fits.append(Data(repeating: 0, count: 5_760 - fits.count))

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).fits")
        try fits.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let rendered = try SeizaCore.render(url: url, maxDimension: 4_096)
        XCTAssertEqual(rendered.image.width, 2)
        XCTAssertEqual(rendered.image.height, 2)
        XCTAssertEqual(rendered.image.bitsPerComponent, 8)
        let histogram = try XCTUnwrap(rendered.metadata.displayHistogram)
        XCTAssertTrue(histogram.isValid)
        XCTAssertEqual(histogram.red.reduce(0, +), 4)
        XCTAssertEqual(histogram.green.reduce(0, +), 4)
        XCTAssertEqual(histogram.blue.reduce(0, +), 4)
        let inputHistogram = try XCTUnwrap(rendered.metadata.inputHistogram)
        XCTAssertTrue(inputHistogram.isValid)
        XCTAssertEqual(inputHistogram.upperBound, 65_535)
        XCTAssertEqual(inputHistogram.red.reduce(0, +), 4)
        XCTAssertEqual(rendered.metadata.stretchStages, 1)

        let rendered16 = try SeizaCore.render16(url: url, maxDimension: 4_096)
        XCTAssertEqual(rendered16.image.width, 2)
        XCTAssertEqual(rendered16.image.height, 2)
        XCTAssertEqual(rendered16.image.bitsPerComponent, 16)
        XCTAssertEqual(rendered16.image.bitsPerPixel, 64)
        XCTAssertEqual(rendered16.metadata.displayHistogram?.upperBound, 65_535)
        let rgba16Data = try XCTUnwrap(rendered16.image.dataProvider?.data as Data?)
        let rgba16Samples = rgba16Data.withUnsafeBytes {
            Array($0.bindMemory(to: UInt16.self))
        }
        XCTAssertTrue(
            rgba16Samples.enumerated().contains { index, sample in
                index % 4 != 3 && sample % 257 != 0
            },
            "The Swift boundary must preserve values finer than replicated RGBA8"
        )

        for stretchType in FITSStretchType.allCases {
            var configuration = FITSStretchConfiguration.default
            configuration.type = stretchType
            let variant = try SeizaCore.render(
                url: url,
                maxDimension: 4_096,
                processing: FITSImageProcessingConfiguration(
                    stretchStack: FITSStretchStack(stages: [configuration]),
                    extractsBackground: false
                )
            )
            XCTAssertEqual(variant.image.width, 2, stretchType.title)
            XCTAssertEqual(variant.image.height, 2, stretchType.title)
        }

        var linear = FITSStretchConfiguration.default
        linear.type = .linear
        linear.black = 0.02
        linear.white = 0.9
        let stacked = try SeizaCore.render(
            url: url,
            maxDimension: 4_096,
            processing: FITSImageProcessingConfiguration(
                stretchStack: FITSStretchStack(stages: [.default, linear]),
                extractsBackground: false
            )
        )
        XCTAssertEqual(stacked.metadata.stretchStages, 2)
    }

    @MainActor
    func testSyntheticXISFUsesTheFullAstronomyPipelineThroughSwiftBoundary() async throws {
        let url = try writeSyntheticXISF(
            width: 2,
            height: 2,
            values: [0.001, 0.25, 0.5, 1.0]
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let processing = FITSImageProcessingConfiguration(
            stretchStack: FITSStretchStack(stages: [.identity]),
            extractsBackground: false
        )
        let rendered = try SeizaCore.render(
            url: url,
            maxDimension: 4_096,
            processing: processing
        )
        XCTAssertEqual(rendered.image.width, 2)
        XCTAssertEqual(rendered.image.height, 2)
        XCTAssertEqual(rendered.metadata.format, "XISF")
        XCTAssertEqual(rendered.metadata.headers["OBJECT"]?.description, "M42")
        XCTAssertEqual(rendered.metadata.stretchStages, 1)
        XCTAssertTrue(try XCTUnwrap(rendered.metadata.inputHistogram).isValid)

        let rendered16 = try SeizaCore.render16(
            url: url,
            maxDimension: 4_096,
            processing: processing
        )
        XCTAssertEqual(rendered16.image.bitsPerComponent, 16)
        XCTAssertEqual(rendered16.image.bitsPerPixel, 64)
        XCTAssertEqual(rendered16.metadata.format, "XISF")
        let rgba16Data = try XCTUnwrap(rendered16.image.dataProvider?.data as Data?)
        let rgba16Samples = rgba16Data.withUnsafeBytes {
            Array($0.bindMemory(to: UInt16.self))
        }
        XCTAssertTrue(
            rgba16Samples.enumerated().contains { index, sample in
                index % 4 != 3 && sample % 257 != 0
            },
            "XISF export must preserve values finer than replicated RGBA8"
        )

        let model = ImageDocumentModel(url: url, processingConfiguration: processing)
        try await waitUntil("initial XISF render") {
            if case .loaded = model.loadState { true } else { false }
        }
        XCTAssertTrue(model.supportsAstronomyProcessing)
    }

    func testPlanarColorXISFDoesNotAddColoredEdgePixels() throws {
        let pixelCount = 12
        let url = try writeSyntheticXISF(
            width: 4,
            height: 3,
            planes: 3,
            colorSpace: "RGB",
            values: Array(repeating: 0.1, count: pixelCount)
                + Array(repeating: 0.5, count: pixelCount)
                + Array(repeating: 0.9, count: pixelCount)
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let rendered = try SeizaCore.render(
            url: url,
            processing: FITSImageProcessingConfiguration(
                stretchStack: FITSStretchStack(stages: [.identity]),
                extractsBackground: false
            )
        )
        let rgba = try XCTUnwrap(rendered.image.dataProvider?.data as Data?)
        XCTAssertEqual(rgba.count, pixelCount * 4)
        let bytes = Array(rgba)
        let pixels = stride(from: 0, to: bytes.count, by: 4).map {
            Array(bytes[$0..<$0 + 4])
        }
        let reference = try XCTUnwrap(pixels.first)
        XCTAssertTrue(pixels.allSatisfy { $0 == reference })
        XCTAssertLessThan(reference[0], reference[1])
        XCTAssertLessThan(reference[1], reference[2])
        XCTAssertEqual(reference[3], 255)
    }

    func testBackgroundExtractionRunsBeforeStretchingThroughSwiftBoundary() throws {
        let width = 96
        let height = 72
        var values = [Int16]()
        values.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                values.append(Int16(2_000 + x * 120 + y * 45))
            }
        }
        let url = try writeSyntheticFITS(width: width, height: height, values: values)
        defer { try? FileManager.default.removeItem(at: url) }

        let stack = FITSStretchStack(stages: [.identity])
        let plain = try SeizaCore.render(
            url: url,
            processing: FITSImageProcessingConfiguration(
                stretchStack: stack,
                extractsBackground: false
            )
        )
        var zeroStrength = FITSBackgroundConfiguration.default
        zeroStrength.strength = 0
        let unchanged = try SeizaCore.render(
            url: url,
            processing: FITSImageProcessingConfiguration(
                stretchStack: stack,
                backgroundConfiguration: zeroStrength
            )
        )
        let corrected = try SeizaCore.render(
            url: url,
            processing: FITSImageProcessingConfiguration(
                stretchStack: stack,
                extractsBackground: true
            )
        )

        XCTAssertEqual(corrected.image.width, width)
        XCTAssertEqual(corrected.image.height, height)
        XCTAssertEqual(corrected.metadata.inputHistogram?.upperBound, 1)
        XCTAssertEqual(corrected.metadata.backgroundProcessing?.mode, "subtract")
        XCTAssertEqual(corrected.metadata.backgroundProcessing?.strength, 1)
        XCTAssertEqual(corrected.metadata.backgroundProcessing?.model, "polynomial")
        XCTAssertGreaterThan(
            corrected.metadata.backgroundProcessing?.diagnostics.acceptedSamples ?? 0,
            0
        )
        XCTAssertEqual(
            plain.image.dataProvider?.data as Data?,
            unchanged.image.dataProvider?.data as Data?
        )
        XCTAssertNotEqual(
            plain.image.dataProvider?.data as Data?,
            corrected.image.dataProvider?.data as Data?
        )
    }

    func testDeconvolutionRunsOnLinearPixelsBeforeStretchingThroughSwiftBoundary() throws {
        let size = 41
        let center = size / 2
        var values = [Int16](repeating: 500, count: size * size)
        values[center * size + center] = 20_000
        values[center * size + center - 1] = 10_000
        values[center * size + center + 1] = 10_000
        values[(center - 1) * size + center] = 10_000
        values[(center + 1) * size + center] = 10_000
        let url = try writeSyntheticFITS(width: size, height: size, values: values)
        defer { try? FileManager.default.removeItem(at: url) }

        let stack = FITSStretchStack(stages: [.identity])
        let plain = try SeizaCore.render(
            url: url,
            processing: FITSImageProcessingConfiguration(
                stretchStack: stack,
                extractsBackground: false
            )
        )
        let restored = try SeizaCore.render(
            url: url,
            processing: FITSImageProcessingConfiguration(
                stretchStack: stack,
                extractsBackground: false,
                deconvolution: .default
            )
        )

        XCTAssertEqual(restored.image.width, size)
        XCTAssertEqual(restored.image.height, size)
        XCTAssertNotEqual(
            plain.image.dataProvider?.data as Data?,
            restored.image.dataProvider?.data as Data?
        )
    }

    func testInteractivePreviewCacheReappliesEveryStretchEdit() throws {
        let width = 96
        let height = 72
        var values = [Int16]()
        values.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                values.append(Int16(2_000 + x * 120 + y * 45))
            }
        }
        let url = try writeSyntheticFITS(width: width, height: height, values: values)
        defer { try? FileManager.default.removeItem(at: url) }

        var firstStretch = FITSStretchConfiguration.default
        firstStretch.targetMedian = 0.21
        let first = try SeizaCore.render(
            url: url,
            maxDimension: 2_048,
            processing: FITSImageProcessingConfiguration(
                stretchStack: FITSStretchStack(stages: [firstStretch]),
                extractsBackground: false,
                interactivePreview: true
            )
        )

        var secondStretch = firstStretch
        secondStretch.targetMedian = 0.27
        let second = try SeizaCore.render(
            url: url,
            maxDimension: 2_048,
            processing: FITSImageProcessingConfiguration(
                stretchStack: FITSStretchStack(stages: [secondStretch]),
                extractsBackground: false,
                interactivePreview: true
            )
        )

        XCTAssertNotEqual(
            first.image.dataProvider?.data as Data?,
            second.image.dataProvider?.data as Data?
        )
    }

    func testInteractivePreviewReappliesEveryDeconvolutionEdit() throws {
        let size = 81
        let center = size / 2
        var values = [Int16](repeating: 500, count: size * size)
        values[center * size + center] = 20_000
        for offset in [-2, -1, 1, 2] {
            values[center * size + center + offset] = 8_000
            values[(center + offset) * size + center] = 8_000
        }
        let url = try writeSyntheticFITS(width: size, height: size, values: values)
        defer { try? FileManager.default.removeItem(at: url) }

        var firstDeconvolution = FITSDeconvolutionConfiguration.default
        firstDeconvolution.psfFWHMPixels = 2.0
        let first = try SeizaCore.render(
            url: url,
            maxDimension: 2_048,
            processing: FITSImageProcessingConfiguration(
                stretchStack: FITSStretchStack(stages: [.identity]),
                extractsBackground: false,
                deconvolution: firstDeconvolution,
                interactivePreview: true
            )
        )

        var secondDeconvolution = firstDeconvolution
        secondDeconvolution.psfFWHMPixels = 4.0
        let second = try SeizaCore.render(
            url: url,
            maxDimension: 2_048,
            processing: FITSImageProcessingConfiguration(
                stretchStack: FITSStretchStack(stages: [.identity]),
                extractsBackground: false,
                deconvolution: secondDeconvolution,
                interactivePreview: true
            )
        )

        XCTAssertNotEqual(
            first.image.dataProvider?.data as Data?,
            second.image.dataProvider?.data as Data?
        )
    }

    @MainActor
    func testLatestProgressivePreviewWinsAfterRapidEditsAndCommitsWithoutReload() async throws {
        let width = 96
        let height = 72
        var values = [Int16]()
        values.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                values.append(Int16(2_000 + x * 120 + y * 45))
            }
        }
        let url = try writeSyntheticFITS(width: width, height: height, values: values)
        defer { try? FileManager.default.removeItem(at: url) }

        let model = ImageDocumentModel(url: url)
        try await waitUntil("initial FITS render") {
            if case .loaded = model.loadState { true } else { false }
        }

        var latestStretch = FITSStretchConfiguration.default
        latestStretch.targetMedian = 0.27
        let expected = try SeizaCore.render(
            url: url,
            processing: FITSImageProcessingConfiguration(
                stretchStack: FITSStretchStack(stages: [latestStretch]),
                extractsBackground: false
            )
        )

        for targetMedian in [0.21, 0.23, 0.27] {
            var stretch = FITSStretchConfiguration.default
            stretch.targetMedian = targetMedian
            model.preview(
                stretchStack: FITSStretchStack(stages: [stretch]),
                backgroundConfiguration: nil
            )
        }

        let expectedPixels = expected.image.dataProvider?.data as Data?
        try await waitUntil("latest interactive preview") {
            !model.isPreviewRendering
                && model.image?.dataProvider?.data as Data? == expectedPixels
        }
        XCTAssertEqual(
            model.fullResolutionDisplayImage?.dataProvider?.data as Data?,
            expectedPixels
        )

        model.replaceStretchStack(
            with: FITSStretchStack(stages: [latestStretch]),
            backgroundConfiguration: nil
        )

        if case .loaded = model.loadState {
            XCTAssertEqual(model.exportImage?.dataProvider?.data as Data?, expectedPixels)
        } else {
            XCTFail("Saving a refined preview should not start another render")
        }
    }

    @MainActor
    func testFullRenderCompletesWhileItsThumbnailIsSuspended() async throws {
        let url = try writeSyntheticFITS(width: 8, height: 8, values: (0..<64).map { Int16($0) })
        defer { try? FileManager.default.removeItem(at: url) }
        let processing = SeizaCore.initialProcessing(for: url)
        let thumbnailReady = expectation(description: "Selected frame supplies the queued thumbnail")
        let frameReady = expectation(description: "Full frame completes without resuming thumbnail work")
        ImageRenderQueue.suspendThumbnailWork()
        defer { ImageRenderQueue.resumeThumbnailWork() }

        ImageRenderQueue.renderThumbnail(url: url, processing: processing) { thumbnail in
            XCTAssertNotNil(thumbnail)
            thumbnailReady.fulfill()
        }
        ImageRenderQueue.renderFull(url: url, processing: processing) { result in
            XCTAssertNotNil(try? result.get())
            frameReady.fulfill()
        }
        await fulfillment(of: [thumbnailReady, frameReady], timeout: 5)
    }

    @MainActor
    func testPreviousFrameReuseRequiresTheSameSourceAndRecipe() async throws {
        let url = try writeSyntheticFITS(width: 8, height: 8, values: (0..<64).map { Int16($0) })
        defer { try? FileManager.default.removeItem(at: url) }
        let processing = SeizaCore.initialProcessing(for: url)
        let rendered = try SeizaCore.render(url: url, processing: processing)
        let stamp = try SkySourceStamp.capture(url)
        let cached = PreviousImageCache.Frame(url: url, processing: processing, stamp: stamp, rendered: rendered)

        let cacheHit = expectation(description: "The verified previous frame is reused")
        ImageRenderQueue.renderFull(url: url, processing: processing, reusing: cached) { result in
            XCTAssertTrue((try? result.get().rendered.image) === rendered.image)
            cacheHit.fulfill()
        }
        await fulfillment(of: [cacheHit], timeout: 5)

        let replacement = try writeSyntheticFITS(width: 8, height: 8, values: (100..<164).map { Int16($0) })
        defer { try? FileManager.default.removeItem(at: replacement) }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: replacement, to: url)
        let freshStamp = try SkySourceStamp.capture(url)
        XCTAssertNotEqual(stamp, freshStamp)
        XCTAssertFalse(cached.matches(url: url, processing: processing, stamp: freshStamp))
        let changedRecipe = FITSImageProcessingConfiguration(
            stretchStack: FITSStretchStack(stages: [.identity]), extractsBackground: false
        )
        XCTAssertFalse(cached.matches(url: url, processing: changedRecipe, stamp: stamp))

        let cacheMiss = expectation(description: "The replacement file renders again")
        ImageRenderQueue.renderFull(url: url, processing: processing, reusing: cached) { result in
            let frame = try? result.get()
            XCTAssertEqual(frame?.stamp, freshStamp)
            XCTAssertFalse(frame?.rendered.image === rendered.image)
            cacheMiss.fulfill()
        }
        await fulfillment(of: [cacheMiss], timeout: 5)
    }

    @MainActor
    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(5),
        condition: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() {
            guard clock.now < deadline else {
                XCTFail("Timed out waiting for \(description)")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testPublishedCoreAveragesReducedFITS() throws {
        let values: [Int16] = (0..<64).map { index in
            (index / 8 + index % 8) % 2 == 0 ? Int16.min : Int16.max
        }
        let url = try writeSyntheticFITS(width: 8, height: 8, values: values)
        defer { try? FileManager.default.removeItem(at: url) }
        // Keep this sampling test independent of auto-stretch statistics.
        let processing = FITSImageProcessingConfiguration(
            stretchStack: FITSStretchStack(stages: [.identity]),
            extractsBackground: false
        )
        let full = try SeizaCore.render(url: url, processing: processing)
        let reduced = try SeizaCore.render(url: url, maxDimension: 2, processing: processing)
        XCTAssertEqual(reduced.image.width, 2)
        XCTAssertEqual(reduced.image.height, 2)
        let source = try XCTUnwrap(full.image.dataProvider?.data) as Data
        let output = try XCTUnwrap(reduced.image.dataProvider?.data) as Data
        XCTAssertNotEqual(source[0], source[4])
        for channel in 0..<3 {
            let expected = UInt8((Int(source[channel]) + Int(source[4 + channel]) + 1) / 2)
            for pixel in 0..<4 {
                XCTAssertEqual(output[pixel * 4 + channel], expected)
                XCTAssertEqual(output[pixel * 4 + 3], 255)
            }
        }
    }

    func testAdvancedStretchesRenderThroughNativeImagePipeline() throws {
        let size = 32
        let values: [Int16] = (0..<(size * size)).map { index in Int16(-30000 + (index % 257) * 30) }
        let url = try writeSyntheticFITS(width: size, height: size, values: values)
        defer { try? FileManager.default.removeItem(at: url) }
        var outputs: [Data] = []
        for type in [FITSStretchType.medianAnchor, .layered] {
            var stage = FITSStretchConfiguration.default; stage.type = type
            let processing = FITSImageProcessingConfiguration(stretchStack: FITSStretchStack(stages: [stage]), extractsBackground: false)
            let rendered = try SeizaCore.render16(url: url, maxDimension: 4096, processing: processing)
            XCTAssertEqual(rendered.image.width, size)
            XCTAssertEqual(rendered.image.height, size)
            XCTAssertEqual(rendered.image.bitsPerComponent, 16)
            outputs.append(try XCTUnwrap(rendered.image.dataProvider?.data) as Data)
        }
        XCTAssertNotEqual(outputs[0], outputs[1], "The two native models produce distinct display pixels")
    }

    func testLightReviewPreservesOrderAndIsolatesUnreadableFrames() throws {
        // writeSyntheticFITS adds BZERO 32768. Match the Windows fixture at 600 and 580 ADU.
        var values = [Int16](repeating: Int16.min + 600, count: 160 * 160)
        for y in 0..<160 {
            for x in 0..<160 {
                let dx = x - 80, dy = y - 80
                if dx * dx + dy * dy < 1600 { values[y * 160 + x] = Int16.min + 580 }
            }
        }
        let url = try writeSyntheticFITS(width: 160, height: 160, values: values)
        defer { try? FileManager.default.removeItem(at: url) }
        let paths = [url, url.appendingPathExtension("missing"), url]
        var progress: [Int] = []
        let rows = try LightQualityService.review(paths, fallback: "Ha", panels: nil) { progress.append($0) }
        XCTAssertEqual(progress, [1, 2, 3])
        XCTAssertEqual(rows.map(\.url), paths)
        let first = try XCTUnwrap(rows.first)
        XCTAssertTrue(first.flagged)
        XCTAssertTrue(first.assessment.flags.contains("dark_center"))
        XCTAssertEqual(first.metrics?.centerDrop, 20)
        XCTAssertEqual(first.assessment.peers, 1)
        XCTAssertTrue(rows[1].unscored)
        XCTAssertNil(rows[1].metrics)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    private func writeSyntheticFITS(
        width: Int,
        height: Int,
        values: [Int16]
    ) throws -> URL {
        XCTAssertEqual(values.count, width * height)
        var fits = Data()
        for value in [
            "SIMPLE  =                    T",
            "BITPIX  =                   16",
            "NAXIS   =                    2",
            String(format: "NAXIS1  = %20d", width),
            String(format: "NAXIS2  = %20d", height),
            "BZERO   =                32768",
            "END",
        ] {
            let card = value.padding(toLength: 80, withPad: " ", startingAt: 0)
            fits.append(try XCTUnwrap(card.data(using: .ascii)))
        }
        fits.append(Data(repeating: 0x20, count: 2_880 - fits.count))
        for value in values {
            var bigEndian = value.bigEndian
            withUnsafeBytes(of: &bigEndian) { fits.append(contentsOf: $0) }
        }
        let paddedLength = ((fits.count + 2_879) / 2_880) * 2_880
        fits.append(Data(repeating: 0, count: paddedLength - fits.count))

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).fits")
        try fits.write(to: url)
        return url
    }

    private func stackingStarField(width: Int, height: Int) -> [Int16] {
        let stars: [(Double, Double)] = [
            (19.7, 16.4), (71.3, 28.1), (132.2, 34.8), (43.1, 49.7),
            (103.4, 58.3), (22.8, 70.2), (82.7, 76.5), (143.1, 87.8),
            (54.4, 96.2), (116.8, 104.1), (31.2, 113.0), (91.5, 118.4),
        ]
        return (0..<(width * height)).map { index in
            let x = Double(index % width)
            let y = Double(index / width)
            let signal = stars.enumerated().reduce(100.0) { value, entry in
                let (starIndex, position) = entry
                let dx = x - position.0
                let dy = y - position.1
                return value + (900.0 + Double(starIndex) * 130.0)
                    * exp(-(dx * dx + dy * dy) / 3.2)
            }
            return Int16(signal.rounded())
        }
    }

    private func writeSyntheticXISF(
        width: Int,
        height: Int,
        planes: Int = 1,
        colorSpace: String = "Gray",
        values: [Float32]
    ) throws -> URL {
        XCTAssertEqual(values.count, width * height * planes)
        var samples = Data()
        for value in values {
            var bitPattern = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bitPattern) { samples.append(contentsOf: $0) }
        }

        let imageTemplate = """
        <Image id="image0" geometry="\(width):\(height):\(planes)" sampleFormat="Float32" bounds="0:1" colorSpace="\(colorSpace)" location="attachment:@OFFSET@:\(samples.count)"><Property id="Observation:Object:Name" type="String">M42</Property></Image>
        """
        var attachmentOffset = 0
        var header = ""
        while true {
            let image = imageTemplate.replacingOccurrences(
                of: "@OFFSET@",
                with: String(attachmentOffset)
            )
            header = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><xisf version=\"1.0\" xmlns=\"http://www.pixinsight.com/xisf\">\(image)</xisf>"
            let nextOffset = 16 + header.utf8.count
            guard nextOffset != attachmentOffset else { break }
            attachmentOffset = nextOffset
        }

        var xisf = Data("XISF0100".utf8)
        var headerLength = UInt32(header.utf8.count).littleEndian
        withUnsafeBytes(of: &headerLength) { xisf.append(contentsOf: $0) }
        xisf.append(Data(repeating: 0, count: 4))
        xisf.append(Data(header.utf8))
        xisf.append(samples)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).xisf")
        try xisf.write(to: url)
        return url
    }
}

final class FITSStretchConfigurationTests: XCTestCase {
    func testAdvancedStretchDefaultsNullSigmaAndValidation() throws {
        var anchor = FITSStretchConfiguration.default
        anchor.type = .medianAnchor
        anchor.blackPointSigma = nil
        anchor.curvesBoost = 0.3; anchor.hdrAmount = 0.4; anchor.normalize = true
        XCTAssertEqual(try JSONDecoder().decode(FITSStretchConfiguration.self, from: anchor.jsonData), anchor)
        anchor.hdrKnee = 1
        XCTAssertNotNil(anchor.validationMessage)
        var layered = FITSStretchConfiguration.default
        layered.type = .layered
        XCTAssertEqual(layered.colorStrategy, .linked)
        XCTAssertNil(layered.validationMessage)
        layered.colorStrategy = .unlinked
        XCTAssertNotNil(layered.validationMessage)
        XCTAssertThrowsError(try JSONDecoder().decode(FITSStretchConfiguration.self, from: layered.jsonData))
        layered.colorStrategy = .linked; layered.scaleSeparation = 7
        XCTAssertNotNil(layered.validationMessage)
    }

    func testLivePreviewStretchesRetainPhysicalDomainAndNativeModels() throws {
        for type in LiveStackRunConfiguration.previewStretchTypes {
            let json = try LiveStackRunConfiguration.previewProcessingJSON(for: type)
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let domain = try XCTUnwrap(request["sample_domain"] as? [String: Any])
            XCTAssertEqual(domain["type"] as? String, "physical-linear")
            let stages = try XCTUnwrap(request["stretch"] as? [[String: Any]])
            let stage = try JSONDecoder().decode(FITSStretchConfiguration.self, from: JSONSerialization.data(withJSONObject: stages[0]))
            XCTAssertEqual(stage.type, type)
            XCTAssertNil(stage.validationMessage)
        }
    }

    func testImageEditCoordinatorSharesAvailabilityAndRequests() {
        let coordinator = ImageEditCommandCoordinator()
        var availabilityChanges = 0
        coordinator.availabilityDidChange = { availabilityChanges += 1 }

        coordinator.updateAvailability(canUndo: true, canRedo: false)
        coordinator.requestUndo()
        coordinator.requestRedo()

        XCTAssertTrue(coordinator.canUndo)
        XCTAssertFalse(coordinator.canRedo)
        XCTAssertEqual(coordinator.undoRequestNumber, 1)
        XCTAssertEqual(coordinator.redoRequestNumber, 0)
        XCTAssertEqual(availabilityChanges, 1)

        coordinator.updateAvailability(canUndo: false, canRedo: true)
        coordinator.requestUndo()
        coordinator.requestRedo()

        XCTAssertEqual(coordinator.undoRequestNumber, 1)
        XCTAssertEqual(coordinator.redoRequestNumber, 1)
        XCTAssertEqual(availabilityChanges, 2)
    }

    func testPreviewRenderPlanTracksVisiblePixelsAtTheCurrentZoom() {
        let fitPlan = ImagePreviewRenderPlan.make(
            sourceWidth: 12_000,
            sourceHeight: 8_000,
            zoom: 0.1,
            displayScale: 2
        )
        XCTAssertEqual(fitPlan.responsiveMaxDimension, 2_400)
        XCTAssertTrue(fitPlan.needsFullResolutionRefinement)

        let zoomedPlan = ImagePreviewRenderPlan.make(
            sourceWidth: 12_000,
            sourceHeight: 8_000,
            zoom: 0.25,
            displayScale: 2
        )
        XCTAssertEqual(zoomedPlan.responsiveMaxDimension, 6_000)
        XCTAssertTrue(zoomedPlan.needsFullResolutionRefinement)

        let sourceResolutionPlan = ImagePreviewRenderPlan.make(
            sourceWidth: 12_000,
            sourceHeight: 8_000,
            zoom: 0.5,
            displayScale: 2
        )
        XCTAssertEqual(sourceResolutionPlan.responsiveMaxDimension, 0)
        XCTAssertFalse(sourceResolutionPlan.needsFullResolutionRefinement)
    }

    func testPreviewRenderPlanFallsBackToTheBoundedBaselineWithoutMetadata() {
        let plan = ImagePreviewRenderPlan.make(
            sourceWidth: nil,
            sourceHeight: nil,
            zoom: 0.1,
            displayScale: 2
        )
        XCTAssertEqual(plan.responsiveMaxDimension, 2_048)
        XCTAssertTrue(plan.needsFullResolutionRefinement)
    }

    func testDefaultConfigurationMatchesTheUpstreamTaggedJSONSchema() throws {
        let configuration = FITSStretchConfiguration.default
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: configuration.jsonData) as? [String: Any]
        )
        let model = try XCTUnwrap(json["model"] as? [String: Any])

        XCTAssertEqual(model["type"] as? String, "auto-mtf")
        XCTAssertEqual(model["target_median"] as? Double, 0.2)
        XCTAssertEqual(model["shadows_clip"] as? Double, -2.8)
        XCTAssertEqual(json["color_strategy"] as? String, "unlinked")
        XCTAssertEqual(json["max_analysis_samples"] as? Int, 200_000)
        XCTAssertNil(configuration.validationMessage)
    }

    func testStretchFamiliesRemainGroupedAndEncodeTheirUpstreamNames() throws {
        XCTAssertEqual(FITSStretchType.automatic, [.autoMtf, .medianAnchor, .layered, .percentileAsinh])
        XCTAssertEqual(FITSStretchType.manual, [.linear, .asinh, .mtf, .ghs])
        XCTAssertEqual(FITSStretchType.utility, [.identity])

        let expectedNames = [
            "auto-mtf", "median-anchor", "layered", "percentile-asinh", "linear", "asinh", "mtf", "ghs", "identity",
        ]
        let encodedNames = try FITSStretchType.allCases.map { type in
            var configuration = FITSStretchConfiguration.default
            configuration.type = type
            let json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: configuration.jsonData) as? [String: Any]
            )
            let model = try XCTUnwrap(json["model"] as? [String: Any])
            return try XCTUnwrap(model["type"] as? String)
        }
        XCTAssertEqual(encodedNames, expectedNames)
    }

    func testInvalidDependentParametersAreRejectedBeforeRendering() {
        var configuration = FITSStretchConfiguration.default
        configuration.type = .ghs
        configuration.symmetryPoint = 0.25
        configuration.protectShadows = 0.5
        XCTAssertNotNil(configuration.validationMessage)

        configuration.protectShadows = 0.1
        configuration.protectHighlights = 0.9
        XCTAssertNil(configuration.validationMessage)
    }

    func testStretchStackEncodesAsAnOrderedJSONArray() throws {
        var second = FITSStretchConfiguration.default
        second.type = .linear
        second.black = 0.1
        second.white = 0.8
        let stack = FITSStretchStack(stages: [.default, second])
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: stack.jsonData) as? [[String: Any]]
        )

        XCTAssertEqual(json.count, 2)
        XCTAssertEqual((json[0]["model"] as? [String: Any])?["type"] as? String, "auto-mtf")
        XCTAssertEqual((json[1]["model"] as? [String: Any])?["type"] as? String, "linear")
    }

    func testProcessingConfigurationWrapsTheStackAndOptionalLinearSteps() throws {
        let withoutBackground = FITSImageProcessingConfiguration(
            stretchStack: FITSStretchStack(stages: [.default, .identity]),
            extractsBackground: false
        )
        let plainJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: withoutBackground.jsonData) as? [String: Any]
        )
        XCTAssertEqual((plainJSON["stretch"] as? [Any])?.count, 2)
        XCTAssertNil(plainJSON["background"])
        XCTAssertNil(plainJSON["deconvolution"])

        var deconvolution = FITSDeconvolutionConfiguration.default
        deconvolution.psfFWHMPixels = 2.8
        let withBackground = FITSImageProcessingConfiguration(
            stretchStack: .default,
            backgroundConfiguration: .default,
            deconvolution: deconvolution
        )
        let processedJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: withBackground.jsonData) as? [String: Any]
        )
        let background = try XCTUnwrap(processedJSON["background"] as? [String: Any])
        XCTAssertEqual(background["mode"] as? String, "subtract")
        XCTAssertEqual(background["strength"] as? Double, 1)
        let backgroundConfig = try XCTUnwrap(background["config"] as? [String: Any])
        let backgroundModel = try XCTUnwrap(backgroundConfig["model"] as? [String: Any])
        XCTAssertEqual(backgroundModel["kind"] as? String, "automatic")
        XCTAssertEqual(backgroundModel["max_degree"] as? Int, 2)
        XCTAssertEqual(backgroundModel["allow_radial_basis"] as? Bool, false)
        let deconvolutionJSON = try XCTUnwrap(
            processedJSON["deconvolution"] as? [String: Any]
        )
        XCTAssertEqual(deconvolutionJSON["psf_fwhm_pixels"] as? Double, 2.8)
        XCTAssertEqual(deconvolutionJSON["iterations"] as? Int, 4)
        XCTAssertEqual(deconvolutionJSON["amount"] as? Double, 0.35)
        XCTAssertEqual(deconvolutionJSON["noise_fraction"] as? Double, 0.001)
        XCTAssertEqual(deconvolutionJSON["max_correction"] as? Double, 2.0)
        XCTAssertNotEqual(withBackground.cacheIdentifier, withoutBackground.cacheIdentifier)

        let interactivePreview = FITSImageProcessingConfiguration(
            stretchStack: .default,
            backgroundConfiguration: .default,
            deconvolution: deconvolution,
            interactivePreview: true
        )
        let previewJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: interactivePreview.jsonData) as? [String: Any]
        )
        XCTAssertEqual(previewJSON["interactive_preview"] as? Bool, true)
        XCTAssertNotEqual(interactivePreview.cacheIdentifier, withBackground.cacheIdentifier)
    }

    func testBooleanBackgroundInitializerKeepsTheOldQuadraticModel() throws {
        let processing = FITSImageProcessingConfiguration(
            stretchStack: .default,
            extractsBackground: true
        )
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: processing.jsonData) as? [String: Any]
        )
        let background = try XCTUnwrap(json["background"] as? [String: Any])
        let config = try XCTUnwrap(background["config"] as? [String: Any])
        let model = try XCTUnwrap(config["model"] as? [String: Any])

        XCTAssertEqual(model["kind"] as? String, "polynomial")
        XCTAssertEqual(model["degree"] as? Int, 2)
    }

    func testBackgroundModelsAndGradientStrengthRoundTrip() throws {
        var background = FITSBackgroundConfiguration.default
        background.mode = .divide
        background.strength = 0.7
        background.modelType = .radialBasis
        background.rbfSmoothing = 0.03
        background.maxControlPoints = 256
        let processing = FITSImageProcessingConfiguration(
            stretchStack: .default,
            backgroundConfiguration: background
        )

        let data = try JSONEncoder().encode(processing)
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let encodedBackground = try XCTUnwrap(json["background"] as? [String: Any])
        XCTAssertEqual(encodedBackground["mode"] as? String, "divide")
        XCTAssertEqual(encodedBackground["strength"] as? Double, 0.7)
        let config = try XCTUnwrap(encodedBackground["config"] as? [String: Any])
        let model = try XCTUnwrap(config["model"] as? [String: Any])
        XCTAssertEqual(model["kind"] as? String, "radial_basis")
        XCTAssertEqual(model["smoothing"] as? Double, 0.03)
        XCTAssertEqual(model["max_control_points"] as? Int, 256)
        XCTAssertEqual(
            try JSONDecoder().decode(FITSImageProcessingConfiguration.self, from: data),
            processing
        )

        var weaker = background
        weaker.strength = 0.5
        XCTAssertNotEqual(
            FITSImageProcessingConfiguration(
                stretchStack: .default,
                backgroundConfiguration: weaker
            ).cacheIdentifier,
            processing.cacheIdentifier
        )
    }

    func testLegacyBackgroundRecipeKeepsTheOldPolynomialDefault() throws {
        let processing = FITSImageProcessingConfiguration(
            stretchStack: .default,
            extractsBackground: false
        )
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: processing.jsonData) as? [String: Any]
        )
        json["background"] = ["mode": "subtract"]
        let data = try JSONSerialization.data(withJSONObject: json)

        let decoded = try JSONDecoder().decode(
            FITSImageProcessingConfiguration.self,
            from: data
        )

        XCTAssertEqual(decoded.backgroundConfiguration?.modelType, .polynomial)
        XCTAssertEqual(decoded.backgroundConfiguration?.polynomialDegree, 2)
    }

    func testLegacyBackgroundRecipeRejectsInvalidStrength() throws {
        let processing = FITSImageProcessingConfiguration(
            stretchStack: .default,
            extractsBackground: false
        )
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: processing.jsonData) as? [String: Any]
        )
        json["background"] = ["mode": "subtract", "strength": -1]
        let data = try JSONSerialization.data(withJSONObject: json)

        XCTAssertThrowsError(
            try JSONDecoder().decode(FITSImageProcessingConfiguration.self, from: data)
        )
    }

    func testProcessingRecipeRoundTripsThroughTheMacPasteboard() throws {
        var ghs = FITSStretchConfiguration.default
        ghs.type = .ghs
        ghs.stretchFactor = 4.2
        ghs.localIntensity = 1.5
        ghs.symmetryPoint = 0.2
        ghs.protectShadows = 0.05
        ghs.protectHighlights = 0.9
        var deconvolution = FITSDeconvolutionConfiguration.default
        deconvolution.iterations = 3
        let processing = FITSImageProcessingConfiguration(
            stretchStack: FITSStretchStack(stages: [.default, ghs]),
            extractsBackground: true,
            deconvolution: deconvolution
        )
        let pasteboard = NSPasteboard(name: .init("fyi.seiza.tests.\(UUID().uuidString)"))

        try ImageProcessingClipboard.copy(processing, to: pasteboard)

        XCTAssertEqual(try ImageProcessingClipboard.read(from: pasteboard), processing)
        XCTAssertNotNil(pasteboard.string(forType: .string))
    }

    func testEveryStretchModelRoundTripsThroughRecipeJSON() throws {
        for type in FITSStretchType.allCases {
            var stage = FITSStretchConfiguration.default
            stage.type = type
            let processing = FITSImageProcessingConfiguration(
                stretchStack: FITSStretchStack(stages: [stage]),
                extractsBackground: false
            )

            let data = try JSONEncoder().encode(processing)
            let decoded = try JSONDecoder().decode(
                FITSImageProcessingConfiguration.self,
                from: data
            )

            XCTAssertEqual(decoded, processing, type.title)
        }
    }

    func testDeconvolutionConfigurationRejectsUnsafeOrInvalidValues() {
        var configuration = FITSDeconvolutionConfiguration.default
        XCTAssertNil(configuration.validationMessage)

        configuration.iterations = 0
        XCTAssertNotNil(configuration.validationMessage)
        configuration = .default
        configuration.psfFWHMPixels = .nan
        XCTAssertNotNil(configuration.validationMessage)
        configuration = .default
        configuration.amount = 1.1
        XCTAssertNotNil(configuration.validationMessage)
    }

    func testStretchHistorySupportsUndoRedoAndClearsDivergentRedo() {
        var history = FITSStretchHistory()
        var linear = FITSStretchConfiguration.default
        linear.type = .linear
        var asinh = FITSStretchConfiguration.default
        asinh.type = .asinh

        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.undo())
        history.apply(linear)
        history.apply(asinh)
        XCTAssertEqual(history.appliedStages.map(\.type), [.autoMtf, .linear, .asinh])

        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current.type, .linear)
        XCTAssertTrue(history.canRedo)
        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.current.type, .asinh)

        XCTAssertTrue(history.undo())
        history.apply(.default)
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.appliedStages.map(\.type), [.autoMtf, .linear, .autoMtf])

        var identity = FITSStretchConfiguration.default
        identity.type = .identity
        history.replace(with: identity)
        XCTAssertEqual(history.appliedStages.map(\.type), [.identity])
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.appliedStages.map(\.type), [.autoMtf, .linear, .autoMtf])

        history.updateCurrent(identity)
        XCTAssertEqual(history.appliedStages.map(\.type), [.autoMtf, .linear, .identity])
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.appliedStages.map(\.type), [.autoMtf, .linear, .autoMtf])
    }

    func testStretchHistoryCanStartFromACarriedDirectoryRecipe() {
        var linear = FITSStretchConfiguration.default
        linear.type = .linear
        linear.black = 0.1
        linear.white = 0.8
        let stack = FITSStretchStack(stages: [.default, linear])

        let history = FITSStretchHistory(stack: stack)

        XCTAssertEqual(history.stack, stack)
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)
    }

    @MainActor
    func testDocumentModelStartsFromTheCompleteCarriedProcessingRecipe() {
        var linear = FITSStretchConfiguration.default
        linear.type = .linear
        var deconvolution = FITSDeconvolutionConfiguration.default
        deconvolution.iterations = 3
        let processing = FITSImageProcessingConfiguration(
            stretchStack: FITSStretchStack(stages: [.default, linear]),
            extractsBackground: true,
            deconvolution: deconvolution
        )
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).fits")

        let model = ImageDocumentModel(
            url: missingURL,
            processingConfiguration: processing
        )

        XCTAssertEqual(model.processingConfiguration, processing)
        XCTAssertFalse(model.stretchHistory.canUndo)
    }

    @MainActor
    func testDocumentModelPreservesDirectoryStretchUndoAndRedoHistory() {
        var linear = FITSStretchConfiguration.default
        linear.type = .linear
        linear.black = 0.1
        linear.white = 0.9
        var history = FITSStretchHistory()
        history.apply(linear)
        XCTAssertTrue(history.undo())
        XCTAssertTrue(history.canRedo)
        XCTAssertTrue(history.redo())
        let processing = FITSImageProcessingConfiguration(
            stretchStack: history.stack,
            extractsBackground: false
        )
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).fits")

        let model = ImageDocumentModel(
            url: missingURL,
            processingConfiguration: processing,
            stretchHistory: history
        )

        XCTAssertTrue(model.stretchHistory.canUndo)
        XCTAssertFalse(model.stretchHistory.canRedo)
        model.undoStretch()
        XCTAssertEqual(model.stretchHistory.stack, .default)
        XCTAssertTrue(model.stretchHistory.canRedo)
    }

    @MainActor
    func testDocumentModelUndoesBackgroundOnlyChanges() {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).fits")
        let model = ImageDocumentModel(url: missingURL)
        var background = FITSBackgroundConfiguration.default
        background.mode = .divide
        background.strength = 0.65
        var deconvolution = FITSDeconvolutionConfiguration.default
        deconvolution.amount = 0.2

        model.replaceStretchStack(
            with: .default,
            backgroundConfiguration: background,
            deconvolution: deconvolution
        )

        XCTAssertEqual(model.backgroundConfiguration, background)
        XCTAssertEqual(model.deconvolutionConfiguration, deconvolution)
        XCTAssertTrue(model.stretchHistory.canUndo)

        model.undoStretch()
        XCTAssertNil(model.backgroundConfiguration)
        XCTAssertNil(model.deconvolutionConfiguration)
        XCTAssertEqual(model.stretchHistory.stack, .default)
        XCTAssertTrue(model.stretchHistory.canRedo)

        model.redoStretch()
        XCTAssertEqual(model.backgroundConfiguration, background)
        XCTAssertEqual(model.deconvolutionConfiguration, deconvolution)
        XCTAssertEqual(model.stretchHistory.stack, .default)

        let nextModel = ImageDocumentModel(
            url: missingURL,
            processingConfiguration: model.processingConfiguration,
            stretchHistory: model.stretchHistory,
            linearProcessingHistory: model.linearProcessingHistory
        )
        nextModel.undoStretch()
        XCTAssertNil(nextModel.backgroundConfiguration)
        XCTAssertNil(nextModel.deconvolutionConfiguration)
        XCTAssertEqual(nextModel.stretchHistory.stack, .default)
    }

    func testStretchHistoryCommitsRemovedAndReorderedStagesAsOneUndoStep() {
        var history = FITSStretchHistory()
        var linear = FITSStretchConfiguration.default
        linear.type = .linear
        var asinh = FITSStretchConfiguration.default
        asinh.type = .asinh
        history.apply(linear)
        history.apply(asinh)

        history.replaceStack(with: [asinh, .default])
        XCTAssertEqual(history.appliedStages.map(\.type), [.asinh, .autoMtf])

        history.replaceStack(with: history.appliedStages)
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.appliedStages.map(\.type), [.autoMtf, .linear, .asinh])
        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.appliedStages.map(\.type), [.asinh, .autoMtf])
    }
}

final class OverlayCatalogTests: XCTestCase {
    func testServerCatalogClassificationsRemainStable() {
        let expected: [(String, DeepSkyCatalog)] = [
            ("M 31", .messier),
            ("NGC 7000", .ngc),
            ("IC 434", .ic),
            ("Sh 2-240", .sharplessVDB),
            ("vdB 142", .sharplessVDB),
            ("LBN 331", .lbn),
            ("Ced 214", .cederblad),
            ("LDN 1622", .darkNebulae),
            ("B 33", .darkNebulae),
            ("SNR G184.6-05.8", .supernovaRemnants),
            ("UGC 2885", .ugc),
            ("PGC 2557", .pgc),
            ("Abell 1656", .other),
        ]
        for (name, catalog) in expected {
            XCTAssertEqual(DeepSkyCatalog.classify(name: name, kind: "nebula"), catalog)
        }
        XCTAssertNil(DeepSkyCatalog.classify(name: "Sirius", kind: "star"))
        XCTAssertNil(DeepSkyCatalog.classify(name: "SN 2025abc", kind: "transient"))
        XCTAssertEqual(
            DeepSkyCatalog.allCases.map(\.rawValue),
            [
                "messier", "ngc", "ic", "sharpless-vdb", "lbn", "cederblad",
                "dark-nebulae", "snr", "ugc", "pgc", "other-deep-sky",
            ]
        )
    }
}

final class CatalogSetupPayloadTests: XCTestCase {
    func testCatalogStatusDecodesSolverAndOverlayReadiness() throws {
        let data = Data(
            #"""
            {
              "directory": "/tmp/seiza-catalogs",
              "readyForSolving": true,
              "readyForOverlays": false,
              "starCatalog": {"available": true, "path": "/tmp/seiza-catalogs/stars-deep-gaia17.bin"},
              "blindIndex": {"available": true, "path": "/tmp/seiza-catalogs/blind-gaia16.idx"},
              "objects": {"available": true, "path": "/tmp/seiza-catalogs/objects.bin"},
              "transients": {"available": false, "path": null},
              "minorBodies": {"available": true, "path": "/tmp/seiza-catalogs/minor-bodies.bin"}
            }
            """#.utf8
        )

        let status = try JSONDecoder().decode(CatalogStatus.self, from: data)
        XCTAssertTrue(status.readyForSolving)
        XCTAssertFalse(status.readyForOverlays)
        XCTAssertTrue(status.starCatalog.available)
        XCTAssertFalse(status.transients.available)

        let components = CatalogComponentDisplay.entries(from: status)
        XCTAssertEqual(
            components.map(\.title),
            ["Star catalog", "Blind index", "Deep-sky objects", "Transients", "Minor bodies"]
        )
        XCTAssertEqual(components[0].path, "/tmp/seiza-catalogs/stars-deep-gaia17.bin")
        XCTAssertEqual(
            components.first { $0.id == "transients" },
            CatalogComponentDisplay(
                id: "transients",
                title: "Transients",
                available: false,
                path: nil
            )
        )
    }

    func testVerificationProgressRemainsDeterminateAfterDownload() throws {
        let data = Data(
            #"""
            {
              "phase": "verifying",
              "message": "Verifying and installing stars-deep-gaia17.bin",
              "fileName": "stars-deep-gaia17.bin",
              "filesCompleted": 3,
              "filesTotal": 5,
              "bytesCompleted": 536870912,
              "bytesTotal": 1073741824,
              "writtenBytes": 536870912
            }
            """#.utf8
        )

        let progress = try JSONDecoder().decode(CatalogSetupProgress.self, from: data)
        XCTAssertEqual(progress.phase, .verifying)
        XCTAssertEqual(progress.fractionCompleted, 0.5)
        XCTAssertEqual(progress.filesCompleted, 3)
        XCTAssertEqual(progress.filesTotal, 5)
    }

    func testCatalogSetupPresetABIValuesStayStable() {
        XCTAssertEqual(CatalogSetupPreset.allCases.map(\.rawValue), [0, 6, 7, 8, 5, 1, 2, 100])
        XCTAssertEqual(CatalogSetupPreset.allCases.first, .gaiaDr4)
        XCTAssertEqual(CatalogSetupPreset.gaiaDr4.title, "Gaia DR4 (recommended)")
    }

    func testCatalogPresetInstallStateFollowsItsOwnFolderAndFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in CatalogSetupPreset.gaiaDr3Standard.identifyingFiles {
            try Data().write(to: root.appendingPathComponent(name))
        }
        // A ready DR3 solver in the shared folder says nothing about DR4.
        XCTAssertTrue(CatalogSetupPreset.gaiaDr3Standard.isInstalled(root: root, usesDefaultDirectory: true))
        XCTAssertFalse(CatalogSetupPreset.gaiaDr3Deep.isInstalled(root: root, usesDefaultDirectory: true))
        XCTAssertFalse(CatalogSetupPreset.gaiaDr4.isInstalled(root: root, usesDefaultDirectory: true))

        let dr4 = CatalogSetupPreset.gaiaDr4.destination(root: root, usesDefaultDirectory: true)
        XCTAssertEqual(dr4.lastPathComponent, "gaia-dr4")
        XCTAssertEqual(CatalogSetupPreset.gaiaDr4G17.destination(root: root, usesDefaultDirectory: true).lastPathComponent, "gaia-dr4-g17")
        XCTAssertEqual(CatalogSetupPreset.gaiaDr4SolverG20.destination(root: root, usesDefaultDirectory: true).lastPathComponent, "gaia-dr4-g20")
        XCTAssertEqual(CatalogSetupPreset.gaiaDr4.destination(root: root, usesDefaultDirectory: false), root)
        try FileManager.default.createDirectory(at: dr4, withIntermediateDirectories: true)
        for name in CatalogSetupPreset.gaiaDr4.identifyingFiles {
            try Data().write(to: dr4.appendingPathComponent(name))
        }
        XCTAssertTrue(CatalogSetupPreset.gaiaDr4.isInstalled(root: root, usesDefaultDirectory: true))
        XCTAssertFalse(CatalogSetupPreset.gaiaDr4.isInstalled(root: root, usesDefaultDirectory: false))
        XCTAssertFalse(CatalogSetupPreset.gaiaDr4G17.isInstalled(root: root, usesDefaultDirectory: true))
    }

    func testSuggestedDr4SetKeepsTheInstalledDepth() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func add(_ names: [String], to folder: URL) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in names { try Data().write(to: folder.appendingPathComponent(name)) }
        }
        func suggestion() -> CatalogSetupPreset {
            CatalogSetupPreset.matchingInstalledBase(root: root, usesDefaultDirectory: true)
        }
        XCTAssertEqual(suggestion(), .gaiaDr4)
        try add(CatalogSetupPreset.gaiaDr3Standard.identifyingFiles, to: root)
        XCTAssertEqual(suggestion(), .gaiaDr4Solver)
        try add(["star-distances.bin"], to: root)
        XCTAssertEqual(suggestion(), .gaiaDr4G17)
        // Installing the G≤13 set beside a G≤17 base still suggests G≤17.
        try add(CatalogSetupPreset.gaiaDr4.identifyingFiles, to: root.appendingPathComponent("gaia-dr4"))
        XCTAssertEqual(suggestion(), .gaiaDr4G17)
        try add(CatalogSetupPreset.gaiaDr3Deep.identifyingFiles, to: root)
        XCTAssertEqual(suggestion(), .gaiaDr4SolverG20)
    }

    func testDistanceCoverageRequiresAUsableDatabaseWithSufficientDepth() throws {
        let data = Data(#"{"directory":"/tmp/catalogs","stars":{"available":true,"maxMagnitude":17.0,"starCount":12500000},"objects":{"available":true}}"#.utf8)
        let status = try JSONDecoder().decode(DistanceCatalogStatus.self, from: data)
        XCTAssertTrue(status.ready)
        XCTAssertTrue(status.covers(magnitude: 17))
        XCTAssertFalse(status.covers(magnitude: 17.1))
        XCTAssertEqual(status.stars.starCount, 12_500_000)
    }

    func testNativeDistanceStatusDistinguishesMissingAndCorruptFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let missing = try SeizaCore.distanceCatalogStatus(catalogDirectory: directory)
        XCTAssertFalse(missing.ready)
        XCTAssertFalse(missing.covers(magnitude: 16))
        XCTAssertNil(missing.stars.error)
        try Data("invalid database".utf8).write(to: directory.appendingPathComponent("star-distances.bin"))
        let corrupt = try SeizaCore.distanceCatalogStatus(catalogDirectory: directory)
        XCTAssertFalse(corrupt.stars.available)
        XCTAssertNotNil(corrupt.stars.error)
        XCTAssertNil(corrupt.objects.error)
        XCTAssertEqual(corrupt.directory, directory.path)
    }
}

@MainActor
final class DocumentWindowLifecycleTests: XCTestCase {
    private final class BlockingScan: @unchecked Sendable {
        let started = XCTestExpectation(description: "Discovery started")
        let canceled = XCTestExpectation(description: "Discovery worker canceled")
        private let proceed = DispatchSemaphore(value: 0)

        func scan(_ roots: [URL]) async throws -> ImageCollection.Scan {
            try await ImageCollection.scanInBackground(from: roots) { [self] roots in
                started.fulfill()
                proceed.wait()
                if Task.isCancelled { canceled.fulfill() }
                try Task.checkCancellation()
                return try ImageCollection.scan(from: roots)
            }
        }

        func release() { proceed.signal() }
    }

    func testStackCommandRoutesOnlyToTheRequestedNativeDocumentWindow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let delegate = AppDelegate()
        let item = NSMenuItem(title: "Stack Images…", action: #selector(AppDelegate.stackImages(_:)), keyEquivalent: "")
        XCTAssertTrue(delegate.validateMenuItem(item))
        let images = ["a.fits", "b.fits", "raster.png"].map { root.appendingPathComponent($0) }
        let cards = ["SIMPLE  =                    T", "BITPIX  =                   16", "NAXIS   =                    2", "NAXIS1  =                    2", "NAXIS2  =                    2", "IMAGETYP= 'LIGHT'", "END"]
        var fits = Data(cards.map { $0.padding(toLength: 80, withPad: " ", startingAt: 0) }.joined().utf8)
        fits.append(Data(repeating: 32, count: 2880 - fits.count))
        fits.append(Data(repeating: 0, count: 2880))
        for url in images.prefix(2) { try fits.write(to: url) }
        try Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!.write(to: images[2])
        delegate.open(Array(images.prefix(2)))
        let lightsWindow = try XCTUnwrap(delegate.documentWindow(for: images[0]))
        defer { lightsWindow.close() }
        let host = try XCTUnwrap(lightsWindow.contentViewController as? NSHostingController<ViewerView>)
        XCTAssertEqual(host.rootView.stackableURLs.count, 2)
        let coordinator = host.rootView.stackCommandCoordinator
        let beforeWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        defer {
            for window in NSApp.windows where !beforeWindows.contains(ObjectIdentifier(window)) { window.close() }
        }
        delegate.stackImages(in: lightsWindow)
        XCTAssertEqual(coordinator.requestNumber, 1)

        delegate.open(images[2])
        let rasterWindow = try XCTUnwrap(delegate.documentWindow(for: images[2]))
        defer { rasterWindow.close() }
        let rasterHost = try XCTUnwrap(rasterWindow.contentViewController as? NSHostingController<ViewerView>)
        XCTAssertTrue(rasterHost.rootView.stackableURLs.isEmpty)
        delegate.stackImages(in: rasterWindow)
        XCTAssertEqual(rasterHost.rootView.stackCommandCoordinator.requestNumber, 1)
        XCTAssertEqual(coordinator.requestNumber, 1, "The inactive collection must not receive the command")
    }

    func testClosingDirectoryWindowCancelsDiscoveryWorker() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let probe = BlockingScan()
        defer { probe.release() }
        let delegate = AppDelegate(collectionScanner: { try await probe.scan($0) })
        delegate.open(root)
        let window = try XCTUnwrap(delegate.documentWindow(for: root))
        defer { if window.isVisible { window.close() } }
        await fulfillment(of: [probe.started], timeout: 2)

        window.close()
        probe.release()

        await fulfillment(of: [probe.canceled], timeout: 2)
        XCTAssertNil(delegate.documentWindow(for: root))
    }

    func testClosingWindowCancelsReplacementDiscoveryWorker() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appendingPathComponent("initial.png")
        try Data().write(to: image)
        let probe = BlockingScan()
        defer { probe.release() }
        let delegate = AppDelegate(collectionScanner: { try await probe.scan($0) })
        delegate.open(image)
        let window = try XCTUnwrap(delegate.documentWindow(for: image))
        defer { if window.isVisible { window.close() } }
        delegate.replaceContents(of: window, with: [root])
        await fulfillment(of: [probe.started], timeout: 2)

        window.close()
        probe.release()

        await fulfillment(of: [probe.canceled], timeout: 2)
        XCTAssertNil(delegate.documentWindow(for: image))
    }

    func testReplacingLoadingDirectoryWithImageCancelsDiscoveryWorker() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appendingPathComponent("replacement.png")
        try Data().write(to: image)
        let probe = BlockingScan()
        defer { probe.release() }
        let delegate = AppDelegate(collectionScanner: { try await probe.scan($0) })
        delegate.open(root)
        let window = try XCTUnwrap(delegate.documentWindow(for: root))
        defer { if window.isVisible { window.close() } }
        await fulfillment(of: [probe.started], timeout: 2)

        delegate.replaceContents(of: window, with: [image])
        probe.release()

        await fulfillment(of: [probe.canceled], timeout: 2)
        XCTAssertNil(delegate.documentWindow(for: root))
        XCTAssertTrue(delegate.documentWindow(for: image) === window)
        XCTAssertEqual(window.title, "replacement.png")
    }

    func testDroppedImageReusesWindowAndRekeysDocumentSession() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = directory.appendingPathComponent("first.png")
        let second = directory.appendingPathComponent("second.jpg")
        XCTAssertTrue(FileManager.default.createFile(atPath: first.path, contents: Data()))
        XCTAssertTrue(FileManager.default.createFile(atPath: second.path, contents: Data()))

        let delegate = AppDelegate()
        delegate.open(first)
        let window = try XCTUnwrap(delegate.documentWindow(for: first))
        defer { if window.isVisible { window.close() } }
        XCTAssertEqual(window.title, "first.png")

        delegate.replaceContents(of: window, with: [second])

        XCTAssertNil(delegate.documentWindow(for: first))
        XCTAssertTrue(delegate.documentWindow(for: second) === window)
        XCTAssertEqual(window.title, "second.jpg")

        window.close()
        XCTAssertNil(delegate.documentWindow(for: second))
    }

    func testDirectoryOpenShowsAResponsiveLoadingWindowBeforeDiscoveryCompletes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appendingPathComponent("night/lights/frame.png")
        try FileManager.default.createDirectory(
            at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.default.createFile(atPath: image.path, contents: Data()))

        let delegate = AppDelegate()
        delegate.open(directory)
        let window = try XCTUnwrap(delegate.documentWindow(for: directory))
        defer { if window.isVisible { window.close() } }
        XCTAssertTrue(window.title.hasPrefix("Loading "))

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while window.title != "frame.png", clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(window.title, "frame.png")
    }
}

final class SolvePayloadTests: XCTestCase {
    func testDecodesProjectedOpenNGCOutlinePayload() throws {
        let data = Data(
            #"""
            {
              "centerRaDegrees": 10.0,
              "centerDecDegrees": 20.0,
              "scaleArcsecPerPixel": 1.5,
              "matchedStars": 42,
              "rmsArcsec": 0.7,
              "detectedStars": 50,
              "elapsedMilliseconds": 120,
              "detectedStarPositions": [{"x": 1.0, "y": 2.0}],
              "catalogStarPositions": [{"x": 3.0, "y": 4.0, "magnitude": 5.0}],
              "objectPositions": [{
                "stableId": "openngc:NGC1",
                "name": "NGC 1",
                "commonName": "Test Nebula",
                "kind": "nebula",
                "source": "deep_sky",
                "catalogSource": "OpenNGC",
                "x": 10.0,
                "y": 20.0,
                "semiMajorPixels": 30.0,
                "semiMinorPixels": 15.0,
                "angleDegrees": null,
                "prominence": 0.9,
                "raDegrees": 10.0,
                "decDegrees": 20.0,
                "outlines": [{
                  "geometryId": "openngc:NGC1#outline-1",
                  "sourceRecordId": "openngc:NGC1",
                  "role": "brightness-level",
                  "quality": "catalog",
                  "level": "1",
                  "contours": [{"closed": true, "points": [[11.0, 22.0], [12.0, 23.0], [13.0, 24.0]]}]
                }]
              }],
              "objectCatalogError": null,
              "captureTime": "2025-07-20T12:34:56Z",
              "overlayAvailability": {"deep_sky": true, "named_stars": true, "transients": true, "minor_bodies": true, "grid": true},
              "overlayUnavailableReasons": {},
              "overlayCounts": {"deep_sky": 1, "named_stars": 0, "transients": 0, "minor_bodies": 0},
              "wcs": {"crval": [10.0, 20.0], "crpix": [100.0, 100.0], "cd": [[-0.001, 0.0], [0.0, -0.001]], "sip": null}
            }
            """#.utf8
        )

        let result = try JSONDecoder().decode(SolveResult.self, from: data)
        XCTAssertEqual(result.matchedStars, 42)
        XCTAssertEqual(result.objectPositions[0].displayName, "NGC 1 · Test Nebula")
        XCTAssertEqual(result.objectPositions[0].deepSkyCatalog, .ngc)
        XCTAssertEqual(result.objectPositions[0].catalogSource, "OpenNGC")
        XCTAssertEqual(result.objectPositions[0].outlines[0].role, "brightness-level")
        XCTAssertEqual(result.objectPositions[0].outlines[0].contours[0].points[2], [13.0, 24.0])
        XCTAssertEqual(result.captureTime, "2025-07-20T12:34:56Z")
        XCTAssertEqual(result.overlayAvailability?["minor_bodies"], true)
        XCTAssertEqual(result.overlayCounts?["deep_sky"], 1)
    }
}

final class MosaicPanelGroupingTests: XCTestCase {
    private func frame(_ name: String, ra: Double = 0, dec: Double = 0, rotation: Double = 0) -> SkySolvedFrame {
        let r = rotation * .pi / 180, scale = 0.001
        return SkySolvedFrame(url: URL(fileURLWithPath: "/tmp/\(name)"),
            wcs: WCSResult(crval: [ra, dec], crpix: [499.5, 399.5],
                cd: [[-scale * cos(r), scale * sin(r)], [-scale * sin(r), -scale * cos(r)]], sip: nil),
            width: 1000, height: 800)
    }

    func testLightReviewUsesFreshPanelsAndFilterFallback() throws {
        let frames = (0..<3).map { _ in frame(UUID().uuidString + ".fits") }
        defer { for f in frames { try? FileManager.default.removeItem(at: f.url) } }
        var stamps: [URL: SkySourceStamp] = [:]
        for f in frames {
            try Data([1]).write(to: f.url)
            stamps[f.url] = try .capture(f.url)
        }
        let overlap = [[1.0,0.95,0.2], [0.95,1,0.2], [0.2,0.2,1]]
        let analysis = SkyPanelAnalysis(fields: try SkyPanelGrouping.group(frames, overlaps: overlap),
            failures: [], sources: stamps, solved: frames, overlaps: overlap)
        let lookup = LightQualityService.panelLookup(analysis)
        let first = try XCTUnwrap(lookup(frames[0].url))
        XCTAssertEqual(lookup(frames[1].url), first)
        XCTAssertNotEqual(lookup(frames[2].url), first)
        try Data([1,2]).write(to: frames[0].url)
        XCTAssertNil(lookup(frames[0].url))
        XCTAssertNil(LightQualityService.panelLookup(nil)(frames[1].url))
        XCTAssertEqual(LightQualityService.filter(for: frame("light_Ha.fit").url, fallback: "OIII"), "Ha")
        XCTAssertEqual(LightQualityService.filter(for: frame("light.fit").url, fallback: " o3 "), "OIII")
        XCTAssertNil(LightQualityService.filter(for: frame("light.fit").url, fallback: " "))
    }

    func testUnconfirmedSolutionsAreExcluded() throws {
        func solution(_ route: String, _ matches: Int) throws -> SolveResult {
            let json = """
            {"centerRaDegrees":0,"centerDecDegrees":0,"scaleArcsecPerPixel":3.6,
             "matchedStars":\(matches),"rmsArcsec":0.5,"detectedStars":30,"elapsedMilliseconds":1,
             "detectedStarPositions":[],"catalogStarPositions":[],"objectPositions":[],
             "solvedFrom":"\(route)","wcs":{"crval":[0,0],"crpix":[499.5,399.5],"cd":[[-0.001,0],[0,-0.001]]}}
            """
            return try JSONDecoder().decode(SolveResult.self, from: Data(json.utf8))
        }
        XCTAssertThrowsError(try SkyPanelService.validateSolution(solution("header-unchecked", 30)))
        XCTAssertThrowsError(try SkyPanelService.validateSolution(solution("header-checked", 0)))
        XCTAssertThrowsError(try SkyPanelService.validateSolution(solution("blind", 0)))
        XCTAssertNoThrow(try SkyPanelService.validateSolution(solution("blind", 30)))
    }

    func testRepeatClusteringDoesNotSwallowDitherChains() throws {
        let fields = try SkyPanelGrouping.group([frame("a"), frame("b"), frame("c"), frame("d")],
            overlaps: [[1,0.9,0.8,0], [0.9,1,0.9,0], [0.8,0.9,1,0], [0,0,0,1]])
        XCTAssertEqual(fields.count, 2)
        XCTAssertEqual(fields[0].panels.count, 2)
        XCTAssertEqual(fields[0].panels[0].frames.count, 2)
        XCTAssertThrowsError(try SkyPanelGrouping.group([frame("a")], overlaps: [[.nan]]))
        XCTAssertThrowsError(try SkyPanelGrouping.group([frame("a")], overlaps: []))
    }

    func testSelectedTopologyExcludesDeselectedAndOtherFilterBridges() throws {
        let frames = [frame("1_Ha.fits"), frame("2_OIII.fits"), frame("3_Ha.fits"), frame("4_Ha.fits")]
        let overlaps: [[Double]] = [[1,0.2,0,0], [0.2,1,0.2,0], [0,0.2,1,0], [0,0,0,1]]
        let analysis = SkyPanelAnalysis(fields: try SkyPanelGrouping.group(frames, overlaps: overlaps),
            failures: [], sources: [:], solved: frames, overlaps: overlaps)
        XCTAssertEqual(analysis.selectedGroups(frames.map(\.url), splitByFilter: true).count, 4)
        let removedBridge = analysis.selectedGroups([frames[0].url, frames[2].url], splitByFilter: false)
        XCTAssertEqual(removedBridge.count, 2)
        // Any filter's panels can connect a canvas that filters share;
        // islands and separate fields never share one.
        let groups = analysis.selectedGroups(frames.map(\.url), splitByFilter: true)
        XCTAssertEqual(Set(groups.prefix(3).map(\.canvasKey)).count, 1)
        XCTAssertNotNil(groups[0].canvasKey)
        XCTAssertNotEqual(groups[3].canvasKey, groups[0].canvasKey)
        XCTAssertTrue(ImageStackGrouping.canShareCanvas(groups))
        XCTAssertEqual(Set(removedBridge.map(\.canvasKey)).count, 2)
        XCTAssertFalse(ImageStackGrouping.canShareCanvas(removedBridge))
        XCTAssertEqual(Set(removedBridge.map(\.filenameSuffix)).count, 2)
        let last = try XCTUnwrap(analysis.selectedGroups([frames[3].url], splitByFilter: false).first)
        XCTAssertEqual(last.title, "Sky field 2")
    }

    func testPublishedFootprintsHandleRotationRaWrapPolesAndSIP() throws {
        let frames = [frame("a", ra: 359.8), frame("b", ra: 0.2),
            frame("c", ra: 359.8, rotation: 180), frame("d", ra: 180)]
        let matrix = try SkyPanelService.overlapMatrix(frames)
        XCTAssertEqual(matrix[0][1], 0.6, accuracy: 0.001)
        XCTAssertEqual(matrix[0][2], 1, accuracy: 1e-6)
        XCTAssertEqual(matrix[0][3], 0)
        let polar = try SkyPanelService.overlapMatrix([frame("p", ra: 359.9, dec: 89.8),
            frame("q", ra: 359.9, dec: 89.8, rotation: 180)])
        XCTAssertEqual(polar[0][1], 1, accuracy: 1e-6)
        let sip = SIPResult(order: 2, a: [0,0,0,0,0,1e-5,0,0,0], b: [0,0,0,0,0,0,0,1e-5,0], ap: [], bp: [])
        let a = frames[0]
        let curved = SkySolvedFrame(url: a.url, wcs: WCSResult(crval: a.wcs.crval, crpix: a.wcs.crpix, cd: a.wcs.cd, sip: sip),
            width: a.width, height: a.height)
        let same = try SkyPanelService.overlapMatrix([curved, curved])
        XCTAssertEqual(same[0][1], 1, accuracy: 0.01)
    }

    func testPanelAnalysisAbove512LightsReachesCatalogValidation() throws {
        let catalog = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: catalog) }
        let urls = (0..<513).map { URL(fileURLWithPath: "/tmp/light\($0).fits") }
        XCTAssertThrowsError(try SkyPanelService.analyze(urls, catalog: catalog, progress: { _ in })) {
            XCTAssertTrue($0.localizedDescription.contains("Install solving catalogs"), $0.localizedDescription)
        }
    }

    func testFootprintComparisonAndGroupingAbove512KeepEveryLight() throws {
        let frames = (0..<513).map { frame("frame\($0).fits", ra: $0 < 256 ? 0 : 180) }
        var batches = 0
        let matrix = try SkyPanelService.overlapMatrix(frames) { _ in batches += 1 }
        XCTAssertGreaterThan(batches, 1)
        XCTAssertEqual(matrix.count, 513)
        XCTAssertTrue(matrix.allSatisfy { $0.count == 513 })
        XCTAssertEqual(matrix[0][255], 1, accuracy: 1e-6)
        XCTAssertEqual(matrix[0][512], 0)
        XCTAssertEqual(matrix[512][256], 1, accuracy: 1e-6)
        let fields = try SkyPanelGrouping.group(frames, overlaps: matrix)
        XCTAssertEqual(fields.count, 2)
        XCTAssertEqual(fields.map { $0.panels.flatMap(\.frames).count }.sorted(), [256, 257])
        XCTAssertEqual(Set(fields.flatMap(\.panels).flatMap(\.frames).map(\.url)), Set(frames.map(\.url)))
    }

    func testLargeFootprintComparisonHonorsCancellationBetweenBatches() async throws {
        let frames = (0..<513).map { frame("frame\($0).fits") }
        let task = Task {
            try SkyPanelService.overlapMatrix(frames) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await task.value
            XCTFail("A canceled footprint comparison must not publish a matrix")
        } catch is CancellationError {}
    }

    func testSymlinkSelectionsTrackTargetChangesAndRetargeting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target.fits")
        let other = root.appendingPathComponent("other.fits")
        let link = root.appendingPathComponent("light.fits")
        try Data("original".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let analysis = SkyPanelAnalysis(fields: [], failures: [], sources: [link: try .capture(link)], solved: [], overlaps: [])
        XCTAssertTrue(analysis.sourcesUnchanged([link]))
        try Data("changed target".utf8).write(to: target)
        XCTAssertFalse(analysis.sourcesUnchanged([link]))
        let updated = SkyPanelAnalysis(fields: [], failures: [], sources: [link: try .capture(link)], solved: [], overlaps: [])
        try Data(contentsOf: target).write(to: other)
        let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
        try FileManager.default.setAttributes([.modificationDate: try XCTUnwrap(attributes[.modificationDate])], ofItemAtPath: other.path)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        XCTAssertFalse(updated.sourcesUnchanged([link]))
    }

    func testOutputsProtectExcludedInputsAndTheirHardLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let excluded = root.appendingPathComponent("excluded.fits")
        let alias = root.appendingPathComponent("alias.fits")
        let original = Data("excluded source".utf8)
        try original.write(to: excluded)
        try FileManager.default.linkItem(at: excluded, to: alias)
        for output in [excluded, alias] {
            let request = ImageStackRequest(inputs: [root.appendingPathComponent("a.fits"), root.appendingPathComponent("b.fits")],
                output: output, options: ImageStackOptions(), calibration: ImageStackCalibration(),
                additionalProtectedSources: [excluded])
            XCTAssertThrowsError(try ImageStackEngine.stack(request: request,
                cancellation: ImageStackCancellation(), progress: { _ in })) {
                    XCTAssertTrue($0.localizedDescription.contains("not a light"), $0.localizedDescription)
                }
            XCTAssertEqual(try Data(contentsOf: excluded), original)
        }
    }

    func testChangedMissingOrReplacedSourcesInvalidateSelections() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("original".utf8).write(to: url)
        let analysis = SkyPanelAnalysis(fields: [], failures: [], sources: [url: try .capture(url)], solved: [], overlaps: [])
        XCTAssertTrue(analysis.sourcesUnchanged([url]))
        try Data("changed source".utf8).write(to: url)
        XCTAssertFalse(analysis.sourcesUnchanged([url]))
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(analysis.sourcesUnchanged([url]))
    }
}

final class StackingGPUOptionsTests: XCTestCase {
    func testPersistentPreferenceDefaultsToAutomaticAndPreservesOtherSettings() throws {
        let name = "Seiza-GPU-Test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("catalogs", forKey: "catalogDirectory")
        XCTAssertTrue(StackingPreferences.usesGPU(in: defaults))
        defaults.set(false, forKey: "useGpuForStacking")
        XCTAssertFalse(StackingPreferences.usesGPU(in: try XCTUnwrap(UserDefaults(suiteName: name))))
        XCTAssertEqual(defaults.string(forKey: "catalogDirectory"), "catalogs")
    }

    func testSnapshotsPayloadAndProcessingCompatibility() throws {
        var options = ImageStackOptions()
        let automatic = String(decoding: try options.jsonData, as: UTF8.self)
        XCTAssertNil((try JSONSerialization.jsonObject(with: options.jsonData) as? [String: Any])?["gpu"])
        let snapshot = options
        options.useGPU = false
        let cpu = String(decoding: try options.jsonData, as: UTF8.self)
        XCTAssertTrue(snapshot.useGPU)
        XCTAssertFalse(try ImageStackOptions.savedUsesGPU(cpu))
        XCTAssertTrue(try ImageStackOptions.savedUsesGPU(automatic))
        XCTAssertTrue(ImageStackOptions.sameProcessingOptions(cpu, automatic))
        options.sigmaLow = 4
        XCTAssertFalse(ImageStackOptions.sameProcessingOptions(cpu, String(decoding: try options.jsonData, as: UTF8.self)))
        for bad in ["null", "[]", "bad", "{\"gpu\":{\"enabled\":\"bad\"}}", "{\"gpu\":{\"enabled\":1}}"] {
            XCTAssertThrowsError(try ImageStackOptions.savedUsesGPU(bad))
            XCTAssertFalse(ImageStackOptions.sameProcessingOptions(bad, automatic))
        }
    }

    func testGPUPlanningBudgetAndResumeCompatibility() throws {
        var options = ImageStackOptions()
        let original = String(decoding: try options.jsonData, as: UTF8.self)
        options.gpuBudgetMiB = 2048
        options.useGPU = false
        let updated = try options.applyingGPU(to: original)
        let gpu = try JSONSerialization.jsonObject(with: Data(options.gpuJSON.utf8)) as! [String: Any]
        XCTAssertEqual(gpu["memory_bytes"] as? Int, 2_147_483_648)
        XCTAssertEqual(gpu["enabled"] as? Bool, false)
        XCTAssertTrue(ImageStackOptions.sameProcessingOptions(original, updated))
        for invalid in ["{\"gpu\":{\"memory_bytes\":0}}", "{\"gpu\":{\"memory_bytes\":-1}}", "{\"gpu\":{\"memory_bytes\":true}}", "{\"gpu\":{\"concurrency\":1.5}}"] {
            XCTAssertFalse(ImageStackOptions.sameProcessingOptions(original, invalid))
        }
        options.canvasMode = .expanded; options.normalization = .local
        XCTAssertNotNil(options.validationMessage)
        options.normalization = .localBackground
        XCTAssertNil(options.validationMessage)
    }

    func testAppendedSNRFieldUsesThePublishedABI() {
        XCTAssertEqual(MemoryLayout<SeizaSnrSample>.size, 80)
        var value = SeizaSnrSample()
        value.bin_factor = 2
        XCTAssertEqual(value.bin_factor, 2)
    }
}

final class StackSetupStatusTests: XCTestCase {
    func testProcessingFailureIsNotMaskedByValidationOrCancellation() throws {
        let failure = try XCTUnwrap(StackSetupStatus(error: "Cannot write output.", validation: "Select two lights.", notice: "Cancelled."))
        XCTAssertTrue(failure.isFailure)
        XCTAssertTrue(failure.message.contains("Cannot write output."))
        XCTAssertNotEqual(failure.symbol, "info.circle")
    }
    func testCancellationAndValidationAreNotProcessingFailures() throws {
        XCTAssertFalse(try XCTUnwrap(StackSetupStatus(error: nil, validation: nil, notice: "Cancelled.")).isFailure)
        XCTAssertFalse(try XCTUnwrap(StackSetupStatus(error: nil, validation: "Select two lights.", notice: nil)).isFailure)
        XCTAssertNil(StackSetupStatus(error: nil, validation: nil, notice: nil))
    }
}

final class ColorToolsIntegrationTests: XCTestCase {
    private func fixture(_ directory: URL, name: String, width: Int = 16, channels: Int = 1, values: [Float], display: Bool = false, headerCards: [String] = []) throws -> URL {
        var cards = ["SIMPLE  =                    T", "BITPIX  =                  -32", "NAXIS   =                    \(channels == 1 ? 2 : 3)", "NAXIS1  =                    \(width)", "NAXIS2  =                    4"]
        if channels > 1 { cards.append("NAXIS3  =                    \(channels)") }
        if display { cards.append("SEIZATRF= 'DISPLAY'") }
        cards += headerCards
        cards.append("END")
        var data = Data(cards.map { $0.padding(toLength: 80, withPad: " ", startingAt: 0) }.joined().utf8)
        data.append(Data(repeating: 32, count: (2880 - data.count % 2880) % 2880))
        for i in 0..<(width * 4 * channels) {
            var bits = values[i % values.count].bitPattern.bigEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        data.append(Data(repeating: 0, count: (2880 - data.count % 2880) % 2880))
        let url = directory.appendingPathComponent(name); try data.write(to: url); return url
    }
    private func directory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
    func testSharedHeaderReadKeepsCommentaryWithoutDecodingSamples() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let file = try fixture(root, name: "header-only.FTS", values: [0.3], display: true, headerCards: [
            "FILTER  = 'Ha'", "HISTORY Calibrated with a master dark", "COMMENT Header-only fixture"])
        // A valid header but missing samples: rendering must fail, header inspection must succeed.
        try Data(contentsOf: file).prefix(2880).write(to: file)
        let header = try SeizaCore.readHeader(url: file)
        XCTAssertEqual(header.headers["FILTER"]?.description, "Ha")
        XCTAssertEqual(header.history, ["Calibrated with a master dark"])
        XCTAssertEqual(header.comments, ["Header-only fixture"])
        XCTAssertTrue(SeizaCore.isDisplayProduct(file))
        XCTAssertEqual(SeizaCore.initialProcessing(for: file).stretchStack.stages, [.identity])
        XCTAssertThrowsError(try SeizaCore.render(url: file))
    }

    func testSharedXISFHeaderIncludesPixInsightSolutionAndTransferMarker() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        func vector(_ name: String, _ dimensions: String, _ values: [Double]) -> String {
            let bytes = values.flatMap { value -> [UInt8] in
                var bits = value.bitPattern.littleEndian
                return withUnsafeBytes(of: &bits) { Array($0) }
            }
            let hex = bytes.map { String(format: "%02x", $0) }.joined()
            let kind = dimensions.hasPrefix("rows") ? "F64Matrix" : "F64Vector"
            return "<Property id=\"AstrometricSolution:\(name)\" type=\"\(kind)\" \(dimensions) location=\"inline:hex\">\(hex)</Property>"
        }
        let properties = """
        <Property id="AstrometricSolution:Version" type="String">1.3</Property>
        <Property id="AstrometricSolution:ProjectionSystem" type="String">Gnomonic</Property>
        """ + vector("ReferenceCelestialCoordinates", "length=\"2\"", [83.8, -5.4])
            + vector("ReferenceImageCoordinates", "length=\"2\"", [100.5, 80.5])
            + vector("LinearTransformationMatrix", "rows=\"2\" columns=\"2\"", [-0.0002, 0, 0, 0.0002])
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?><xisf version="1.0" xmlns="http://www.pixinsight.com/xisf">
        <Image geometry="16:4:1" sampleFormat="Float32" colorSpace="Gray" location="attachment:4096:256">
        <FITSKeyword name="SEIZATRF" value="'DISPLAY'"/><FITSKeyword name="FILTER" value="'OIII'"/>
        \(properties)</Image></xisf>
        """
        var data = Data("XISF0100".utf8)
        var length = UInt32(xml.utf8.count).littleEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(Data(repeating: 0, count: 4)); data.append(Data(xml.utf8))
        XCTAssertLessThan(data.count, 4096)
        data.append(Data(repeating: 0, count: max(0, 4352 - data.count)))
        let file = root.appendingPathComponent("pixinsight.XISF"); try data.write(to: file)
        let header = try SeizaCore.readHeader(url: file)
        XCTAssertEqual(header.headers["FILTER"]?.description, "OIII")
        guard case .number(let ra) = header.headers["CRVAL1"], case .number(let x) = header.headers["CRPIX1"] else {
            return XCTFail("PixInsight properties must be translated to WCS by the shared reader")
        }
        XCTAssertEqual(ra, 83.8, accuracy: 1e-8)
        XCTAssertEqual(x, 101, accuracy: 1e-8)
        XCTAssertTrue(header.history.isEmpty)
        XCTAssertTrue(header.comments.isEmpty)
        XCTAssertTrue(SeizaCore.isDisplayProduct(file))
    }

    func testSharedHeaderReadReportsNativeFailure() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("missing.fits")
        XCTAssertThrowsError(try SeizaCore.readHeader(url: missing)) { error in
            XCTAssertTrue(error.localizedDescription.contains("missing.fits"))
        }
        XCTAssertFalse(SeizaCore.isDisplayProduct(missing))
    }

    @MainActor func testIdleStackSetupDoesNotBlockOtherViewerThumbnails() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let a = try fixture(root, name: "light-a.fits", values: [0.2, 0.3])
        let b = try fixture(root, name: "light-b.fits", values: [0.4, 0.5])
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        ImageStackWindowController.present(id: UUID(), urls: [a, b], sourceAccessURLs: [root], onComplete: { _ in })
        let window = try XCTUnwrap(NSApp.windows.first { !windows.contains(ObjectIdentifier($0)) && $0.title == "Stack Images" })
        defer { window.close() }
        let rendered = expectation(description: "A viewer can render thumbnails while setup is idle")
        ImageRenderQueue.renderThumbnail(url: a) { image in
            XCTAssertNotNil(image)
            rendered.fulfill()
        }
        await fulfillment(of: [rendered], timeout: 5)
    }

    func testPreviewSaveUsesBuiltSamplesAndPreservesDisplayTransferAcrossXISF() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let ha = try fixture(root, name: "ha.fits", values: [0.2, 0.3])
        let oxygen = try fixture(root, name: "oxygen.fits", values: [0.4, 0.5])
        var recipe = ColorToolsRecipe(); recipe.paths[0] = ha.path; recipe.paths[1] = oxygen.path
        recipe.aligned = true; recipe.inputDisplay = true; recipe.balance = false
        let built = try await ColorToolsService.shared.run(recipe: recipe, analyze: false, plan: nil, directory: root)
        XCTAssertEqual(built.status, "success")
        let preview = try XCTUnwrap(built.imageURL)
        XCTAssertTrue(SeizaCore.isDisplayProduct(preview))
        XCTAssertEqual(SeizaCore.initialProcessing(for: preview).stretchStack.stages, [.identity])
        XCTAssertEqual(SeizaCore.initialProcessing(for: ha), .default)
        let rendered = try SeizaCore.render(url: preview)
        let pixels = try XCTUnwrap(rendered.image.dataProvider?.data) as Data
        XCTAssertEqual(Int(pixels[0]), 51, accuracy: 1)
        XCTAssertEqual(Int(pixels[1]), 102, accuracy: 1)
        let rendered16 = try SeizaCore.render16(url: preview)
        XCTAssertEqual(rendered16.image.bitsPerComponent, 16)
        let config = try JSONSerialization.jsonObject(with: Data(SeizaCore.renderConfigurationJSON(url: preview, processing: .default).utf8)) as! [String: Any]
        XCTAssertNotNil(config["sample_domain"])
        // A format save must use the preview, even after its original sources disappear.
        try FileManager.default.removeItem(at: ha); try FileManager.default.removeItem(at: oxygen)
        let output = root.appendingPathComponent("saved.xisf")
        try await ColorToolsService.shared.save(preview: built, to: output, sources: recipe.protectedURLs)
        XCTAssertTrue(SeizaCore.isDisplayProduct(output))
        let saved = try SeizaCore.render(url: output)
        XCTAssertEqual(saved.image.dataProvider?.data as Data?, rendered.image.dataProvider?.data as Data?)
        let alias = root.appendingPathComponent("preview-alias.fits")
        try FileManager.default.linkItem(at: preview, to: alias)
        do { try await ColorToolsService.shared.save(preview: built, to: alias, sources: []); XCTFail("Preview hard links must be protected") } catch {}
    }
    func testCancelledPublicationPreservesExistingOutput() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let output = root.appendingPathComponent("existing.fits")
        let old = Data("existing output".utf8); try old.write(to: output)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try ColorToolsService.publish(to: output, sources: []) { try Data("complete but cancelled".utf8).write(to: $0) }
        }
        do { try await task.value; XCTFail("Cancelled publication must not commit") } catch is CancellationError {} catch { throw error }
        XCTAssertEqual(try Data(contentsOf: output), old)
    }

    func testAtomicPublicationRetainsDestinationOnWriterFailure() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let output = root.appendingPathComponent("existing.fits"); let old = Data("original".utf8); try old.write(to: output)
        XCTAssertThrowsError(try ColorToolsService.publish(to: output, sources: []) { staged in
            try Data("partial".utf8).write(to: staged)
            throw ImageStackError.core("simulated writer failure")
        })
        XCTAssertEqual(try Data(contentsOf: output), old)
    }
    func testLargeDisplayImageRendersAndExportsBeyondDeviceBitmapWidth() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let image = try fixture(root, name: "wide.fits", width: 24_000, values: [0.2, 0.4, 0.8], display: true)
        let full = try SeizaCore.render(url: image)
        XCTAssertEqual(full.image.width, 24_000)
        XCTAssertEqual(full.image.height, 4)
        let thumbnail = try SeizaCore.render(url: image, maxDimension: 320)
        XCTAssertLessThanOrEqual(thumbnail.image.width, 320)
        let export = try SeizaCore.render16(url: image)
        XCTAssertEqual(export.image.width, 24_000)
    }
    @MainActor
    func testChangingRecipeInvalidatesFitAndImportResetsScientificConfirmations() throws {
        var sho = ColorToolsRecipe(); sho.palette = "sho"
        XCTAssertEqual(sho.inputLabels, ["Hα", "O III", "S II"])
        let model = ColorToolsModel()
        let plan: [String: Any] = ["coefficients": [0.5], "sources": ["narrowband": ["saturation": 1000], "references": [["saturation": 2000]]]]
        let report: [String: Any] = ["plan": plan, "sources": [["path": "/tmp/ha.fits"], ["path": "/tmp/r.fits"]]]
        try model.importPlan(JSONSerialization.data(withJSONObject: report), url: URL(fileURLWithPath: "/tmp/plan.json"))
        XCTAssertFalse(model.recipe.aligned); XCTAssertFalse(model.recipe.linearConfirmed)
        XCTAssertEqual(model.recipe.paths[0], "/tmp/ha.fits")
        XCTAssertEqual(model.recipe.saturations[1], 2000)
        XCTAssertNotNil(model.plan)
        model.recipe.aligned = true; model.recipe.linearConfirmed = true
        XCTAssertNotNil(model.plan)
        model.recipe.saturations[0] = 900
        XCTAssertNil(model.plan)
        model.close()
    }
}

final class AIFileToolTests: XCTestCase {
    @MainActor
    func testOffCenterDragSelectsSourcePixelsInProcessingPicker() throws {
        var selected: AIRegion?
        let picker = Color.black.overlay {
            GeometryReader { _ in
                AIRegionPicker(width: 1280, height: 1280) { selected = $0 }
            }
        }.frame(width: 160, height: 160)
        let view = NSHostingView(rootView: picker)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 160),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        func findPicker(_ node: NSView) -> AIRegionPicker.Canvas? {
            if let canvas = node as? AIRegionPicker.Canvas { return canvas }
            for subview in node.subviews {
                if let canvas = findPicker(subview) { return canvas }
            }
            return nil
        }
        let canvas = try XCTUnwrap(findPicker(view))
        XCTAssertEqual(canvas.bounds.size, CGSize(width: 160, height: 160))
        let start = NSPoint(x: 40, y: 64), end = NSPoint(x: 96, y: 104)
        func event(_ kind: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: canvas.convert(point, to: nil),
                                             modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        XCTAssertTrue(view.hitTest(view.convert(canvas.convert(start, to: nil), from: nil)) === canvas)
        canvas.mouseDown(with: try event(.leftMouseDown, start))
        canvas.mouseDragged(with: try event(.leftMouseDragged, end))
        canvas.mouseUp(with: try event(.leftMouseUp, end))
        XCTAssertEqual(selected, AIRegion(x: 320, y: 512, width: 448, height: 320))
    }

    func testAIStackRoundTripsWithoutWritingPreviewGeometryOrEnablingNoise() throws {
        var recipe = FITSImageProcessingConfiguration.default
        let sharpen = AIFileToolSettings(tool: .sharpen, backend: "cpu", stars: 0.42, detail: 0.35)
        var stack = AIProcessingStack(sharpen: sharpen)
        XCTAssertTrue(stack.supportsRegion)
        stack.starRemoval = AIFileToolSettings(tool: .starless, halos: 0.2, galaxies: 0.9)
        stack.layer = .galaxies
        XCTAssertTrue(stack.supportsRegion)
        recipe.ai = stack
        recipe.previewRegion = AIRegion(x: 45, y: 30, width: 60, height: 55)
        let data = try JSONEncoder().encode(ProcessingRecipe(recipe))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("aiNoiseReduction"))
        let restored = try ProcessingRecipe.decode(data)
        XCTAssertEqual(restored.ai, stack)
        XCTAssertNil(restored.previewRegion)
        let display = try SeizaCore.renderConfigurationJSON(url: URL(fileURLWithPath: "/M31.fits"), processing: restored)
        XCTAssertFalse(display.contains("aiSharpen"))
        XCTAssertFalse(display.contains("aiStarRemoval"))
        stack.noise = AIProcessing()
        XCTAssertTrue(stack.supportsRegion)
        recipe.ai = stack
        XCTAssertEqual(try ProcessingRecipe.decode(recipe.jsonData).ai, stack)
        stack.starRemoval = nil
        XCTAssertThrowsError(try stack.validate())
        XCTAssertNil(AIProcessingStack().enabled)
    }

    func testRegionalSharpenRequestNeverLeaksIntoTheFullExport() throws {
        let sharpen = AIFileToolSettings(tool: .sharpen)
        let output = try AIFileResult(layers: sharpen.layers)
        let region = AIRegion(x: 3, y: 6, width: 99, height: 100)
        let preview = try sharpen.request(output: output, region: region)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(preview.utf8)) as? [String: Any])
        XCTAssertEqual(value["region"] as? [String: Int], ["x": 3, "y": 6, "width": 99, "height": 100])
        XCTAssertEqual(try sharpen.request(output: output), "{}")
    }

    func testStarRemovalRegionIsTransientAndUsesOnlyTheRequiredStages() throws {
        let region = AIRegion(x: 13, y: 47, width: 55, height: 29)
        let split = AIFileToolSettings(tool: .starless, halos: 0.25, galaxies: 0.2)
        let output = try AIFileResult(layers: split.layers)
        for layer in split.layers {
            var stack = AIProcessingStack(starRemoval: split, layer: layer)
            XCTAssertTrue(stack.supportsRegion)
            let preview = try XCTUnwrap(stack.fileStages(region: region).first)
            let json = try preview.settings.request(output: output, region: preview.region)
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            XCTAssertEqual(request["region"] as? [String: Int], ["x": 13, "y": 47, "width": 55, "height": 29])
            let kept = try XCTUnwrap(request["kept"] as? [String: Double])
            XCTAssertEqual(kept["galaxies"], layer == .stars || layer == .spikes ? 1 : 0.2)
            XCTAssertEqual(kept["halos"], 0.25)

            stack.sharpen = AIFileToolSettings(tool: .sharpen)
            let stages = stack.fileStages(region: region)
            XCTAssertEqual(stages.map { $0.settings.tool }, [.sharpen, .starless])
            XCTAssertEqual(stages.map { $0.region }, [nil, region])
            let full = try XCTUnwrap(stack.fileStages(region: nil).last)
            XCTAssertEqual(full.settings, split)
            XCTAssertNil(full.region)
            XCTAssertFalse(try full.settings.request(output: output, region: full.region).contains("region"))
        }
    }

    func testAIStagesUndoAndRedoTogether() {
        let stack = AIProcessingStack(sharpen: .init(tool: .sharpen), starRemoval: .init(tool: .starless), layer: .stars)
        var history = FITSLinearProcessingHistory(background: nil, deconvolution: nil)
        history.commit(background: nil, deconvolution: nil, ai: stack)
        history.undoAligned()
        XCTAssertNil(history.current.ai)
        history.redoAligned()
        XCTAssertEqual(history.current.ai, stack)
    }


    func testStarRemovalRequestSavesFourLayersAndUsesRetentionShares() throws {
        let settings = AIFileToolSettings(tool: .starless, halos: 0.25, galaxies: 1)
        let result = try AIFileResult(layers: settings.layers)
        let data = Data(try settings.request(output: result, starData: "/catalog/stars.bin", objects: "/catalog/objects.bin").utf8)
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let paths = try XCTUnwrap(request["outputs"] as? [String: String])
        XCTAssertEqual(Set(paths.keys), ["starless", "stars", "spikes", "galaxies"])
        XCTAssertEqual(paths["spikes"], result.url(for: .spikes).path)
        let kept = try XCTUnwrap(request["kept"] as? [String: Double])
        XCTAssertEqual(kept, ["halos": 0.25, "galaxies": 1])
        XCTAssertEqual(request["sources"] as? [String: String], ["starData": "/catalog/stars.bin", "objects": "/catalog/objects.bin"])
    }

    func testCacheKeyCoversSourceSettingsModelDeviceAndCatalog() throws {
        let settings = AIFileToolSettings(tool: .starless, halos: 0.1)
        func key(source: String = "input", options: AIFileToolSettings? = nil, card: String = "card",
                 version: String = "1", backend: String = "cpu", catalog: String = "catalog") throws -> String {
            try AIFileResultCache.key(sourceDigest: source, fileExtension: "fits", settings: options ?? settings,
                card: card, version: version, backend: backend, tile: 256, dependencies: Data(catalog.utf8))
        }
        let first = try key()
        XCTAssertEqual(first, try key())
        XCTAssertNotEqual(first, try key(source: "changed"))
        XCTAssertNotEqual(first, try key(options: .init(tool: .starless, halos: 0.2)))
        XCTAssertNotEqual(first, try key(options: .init(tool: .sharpen)))
        XCTAssertNotEqual(first, try key(card: "replacement"))
        XCTAssertNotEqual(first, try key(version: "2"))
        XCTAssertNotEqual(first, try key(backend: "coreml-gpu"))
        XCTAssertNotEqual(first, try key(catalog: "updated"))
    }

    func testRestartRestoresAllLayersAndNotesButRejectsDamagedSets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = String(repeating: "a", count: 64)
        let cancel = AICancellation()
        let layers = AIFileToolSettings(tool: .starless).layers
        do {
            let output = try AIFileResult(layers: layers)
            for item in layers { try Data(item.rawValue.utf8).write(to: output.url(for: item)) }
            try AIFileResultCache(root: root).store(key, output: output, notes: ["no objects"], cancel: cancel)
        }
        let next = AIFileResultCache(root: root)
        let (loaded, notes) = try XCTUnwrap(next.read(key, layers: layers, cancel: cancel))
        XCTAssertEqual(notes, ["no objects"])
        for item in layers {
            XCTAssertEqual(try Data(contentsOf: loaded.url(for: item)), Data(item.rawValue.utf8))
        }
        let spikes = root.appendingPathComponent(key).appendingPathComponent("diffraction-spikes.fits")
        try Data("broken".utf8).write(to: spikes)
        XCTAssertNil(try next.read(key, layers: layers, cancel: cancel))
        try FileManager.default.removeItem(at: spikes)
        XCTAssertNil(try next.read(key, layers: layers, cancel: cancel))
        XCTAssertEqual(try Data(contentsOf: loaded.url(for: .spikes)), Data("spikes".utf8))
    }

    func testChoosingOutputsPreservesDenoiseInputAndSkipsUnneededStages() throws {
        let stack = AIProcessingStack(noise: AIProcessing(), sharpen: .init(tool: .sharpen),
                                      starRemoval: .init(tool: .starless), layer: .stars)
        XCTAssertEqual(stack.availableOutputs, [.sharpened, .starless, .stars, .spikes, .galaxies, .denoised])
        for output in stack.availableOutputs {
            let run = try stack.exporting([output])
            XCTAssertEqual(run.output, output)
            XCTAssertEqual(run.noise != nil, output == .denoised)
            XCTAssertEqual(run.starRemoval != nil, output != .sharpened)
            XCTAssertEqual(run.sharpen, stack.sharpen)
        }
        XCTAssertEqual(try stack.exporting([.denoised, .galaxies, .sharpened]), stack)
        XCTAssertNil(try stack.exporting([.galaxies, .starless]).noise)
        XCTAssertThrowsError(try stack.exporting([]))
        let noise = AIProcessingStack(noise: AIProcessing())
        XCTAssertEqual(noise.availableOutputs, [.denoised])
        XCTAssertThrowsError(try noise.exporting([.stars]))
        XCTAssertEqual(try noise.exporting([.denoised]), noise)
    }

    func testSaveOutputsWritesOnlyTheSelectedFilesAndCleansUpFailures() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let sharpen = try AIFileResult(layers: [.sharpened])
        let split = try AIFileResult(layers: AIFileToolSettings(tool: .starless).layers)
        let noise = AILinearFile()
        try Data("sharp".utf8).write(to: sharpen.url(for: .sharpened))
        try Data("stars".utf8).write(to: split.url(for: .stars))
        try Data("clean".utf8).write(to: noise.url)
        let prepared = AIPreparedImage(url: noise.url, results: [.sharpen: sharpen, .starless: split],
                                       denoised: noise, notes: [])
        let export = AIFileExport(image: prepared, original: root.appendingPathComponent("M42.fits"))
        let cancel = AICancellation()
        let folder = try export.saveOutputs([.stars, .denoised, .sharpened], in: root, cancel: cancel)
        let expected = ["sharpened.fits": "sharp", "stars.fits": "stars", "denoised.fits": "clean"]
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: folder.path)), Set(expected.keys))
        for (name, contents) in expected {
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), Data(contents.utf8))
        }
        XCTAssertThrowsError(try export.saveOutputs([], in: root, cancel: cancel))
        XCTAssertThrowsError(try export.saveOutputs([.stars, .galaxies], in: root, cancel: cancel))
        cancel.cancel()
        XCTAssertThrowsError(try export.saveOutputs([.stars, .sharpened], in: root, cancel: cancel))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [folder.lastPathComponent])
    }

    func testEvictionLeavesAnOpenLayerSaveableAndProtectsTheOriginal() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let cache = AIFileResultCache(root: root, capacity: 1)
        let first = String(repeating: "a", count: 64), second = String(repeating: "b", count: 64)
        let cancel = AICancellation()
        let original = root.appendingPathComponent("M31.fits")
        let document: AIFileExport
        do {
            let result = try AIFileResult(layers: AIFileToolSettings(tool: .starless).layers)
            for item in result.layers { try Data(item.rawValue.utf8).write(to: result.url(for: item)) }
            try cache.store(first, output: result, notes: [], cancel: cancel)
            try fm.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: root.appendingPathComponent(first).path)
            document = AIFileExport(image: AIPreparedImage(url: result.url(for: .spikes),
                results: [.starless: result], denoised: nil, notes: []), original: original)
            try cache.store(second, output: result, notes: [], cancel: cancel)
        }
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent(first).path))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent(second).path))
        try Data("input".utf8).write(to: original)
        XCTAssertThrowsError(try document.save(to: original, cancel: cancel))
        let target = root.appendingPathComponent("M31-diffraction-spikes.fits")
        try document.save(to: target, cancel: cancel)
        let folder = try document.saveOutputs(Set(AIFileToolSettings(tool: .starless).layers), in: root, cancel: cancel)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: folder.path)),
                       Set(AIFileToolSettings(tool: .starless).layers.map(\.filename)))
        XCTAssertFalse(fm.fileExists(atPath: ProcessingRecipe.url(for: original).path))
        XCTAssertEqual(try Data(contentsOf: target), Data("spikes".utf8))
        XCTAssertEqual(try Data(contentsOf: original), Data("input".utf8))
    }

    func testCanceledIncompleteAndOversizedRunsDoNotEnterTheCache() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let key = String(repeating: "a", count: 64)
        let output = try AIFileResult(layers: [.sharpened])
        let cache = AIFileResultCache(root: root)
        try cache.store(key, output: output, notes: [], cancel: AICancellation())
        try Data("sharpened".utf8).write(to: output.url(for: .sharpened))
        let cancelled = AICancellation()
        cancelled.cancel()
        XCTAssertThrowsError(try cache.store(key, output: output, notes: [], cancel: cancelled))
        try AIFileResultCache(root: root, budget: 3).store(key, output: output, notes: [], cancel: AICancellation())
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}

final class DenoiseProcessingTests: XCTestCase {
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/NoiseModel")

    func testPackagedRuntimeRestoresFullImageAndSelectedRegionOffline() throws {
        guard AIRestoration.supported else { throw XCTSkip("AI requires Apple silicon") }
        let store = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: store) }
        let engine = AIRestoration(store: store)
        let model = try engine.importBundle(fixtures.appendingPathComponent("tiny"))
        let source = fixtures.appendingPathComponent("tiny-input.fits")
        let original = try Data(contentsOf: source)
        var settings = AIProcessing(model: model.name, backend: "cpu", precision: "f32")
        let full = try engine.prepare(source, settings: settings)
        XCTAssertTrue(try engine.prepare(source, settings: settings) === full)
        let header = try SeizaCore.readHeader(url: full.url)
        let size = try SeizaCore.render(url: source).metadata
        let r = AIRegion(x: 2, y: 4, width: 48, height: 50)
        let patch = try engine.prepare(source, settings: settings, region: r)
        XCTAssertEqual(try SeizaCore.render(url: patch.url).image.width, size.width)
        XCTAssertEqual(try SeizaCore.render(url: patch.url).image.height, size.height)
        XCTAssertNotNil(try SeizaCore.readHeader(url: patch.url).headers["MDPREV"])
        XCTAssertNil(header.headers["MDPREV"])
        settings.high = 0
        settings.low = 0
        let reblended = try engine.prepare(source, settings: settings)
        XCTAssertNotEqual(try Data(contentsOf: reblended.url), try Data(contentsOf: full.url))
        XCTAssertEqual(original, try Data(contentsOf: source))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ProcessingRecipe.url(for: source).path))
    }

    @MainActor func testOnlyExplicitSaveChangesSidecar() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("M31.fits")
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("tiny-input.fits"), to: source)
        let original = try Data(contentsOf: source)
        let sidecar = ProcessingRecipe.url(for: source)
        let model = ImageDocumentModel(url: source)
        let stack = FITSStretchStack(stages: [.identity])
        model.preview(stretchStack: stack, backgroundConfiguration: nil)
        model.cancelPreview()
        model.replaceStretchStack(with: stack, backgroundConfiguration: nil)
        model.undoStretch()
        model.redoStretch()
        _ = try SeizaCore.render16(url: source, processing: model.processingConfiguration)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        model.saveProcessing()
        XCTAssertNil(model.processingNotice)
        XCTAssertEqual(sidecar.lastPathComponent, "M31.fits.seiza.json")
        let saved = try Data(contentsOf: sidecar)
        XCTAssertEqual(ImageDocumentModel(url: source).processingConfiguration.stretchStack, stack)
        model.undoStretch()
        XCTAssertEqual(saved, try Data(contentsOf: sidecar))
        let broken = Data("invalid".utf8)
        try broken.write(to: sidecar)
        let reopened = ImageDocumentModel(url: source)
        XCTAssertEqual(reopened.processingConfiguration, .default)
        XCTAssertNotNil(reopened.processingNotice)
        XCTAssertEqual(broken, try Data(contentsOf: sidecar))
        XCTAssertEqual(original, try Data(contentsOf: source))
    }

    func testWindowsRecipePreservesAIAndOmitsPreviewGeometry() throws {
        var recipe = FITSImageProcessingConfiguration.default
        recipe.ai = AIProcessingStack(noise: AIProcessing(model: "noise-tiny", backend: "cpu", precision: "f32", high: 0.7, low: 0.2))
        recipe.previewRegion = AIRegion(x: 0, y: 0, width: 5, height: 5)
        let encoded = try JSONEncoder().encode(ProcessingRecipe(recipe))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(root["schema"] as? String, "org.seiza.image-processing")
        let processing = try XCTUnwrap(root["processing"] as? [String: Any])
        XCTAssertNotNil(processing["aiNoiseReduction"])
        let restored = try ProcessingRecipe.decode(encoded)
        XCTAssertNil(restored.previewRegion)
        XCTAssertEqual(restored.ai, recipe.ai)
    }
}
