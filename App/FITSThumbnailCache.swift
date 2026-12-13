import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

private final class ImageThumbnailBox: NSObject {
    let image: CGImage

    init(_ image: CGImage) {
        self.image = image
    }
}

enum ImageThumbnailCache {
    static let maximumDimension = 320

    private static let diskLimit = 256 * 1_024 * 1_024
    private static let diskTarget = 192 * 1_024 * 1_024
    private static let ioQueue = DispatchQueue(
        label: "fyi.seiza.mac.thumbnail-cache",
        qos: .utility
    )
    private static let memory: NSCache<NSString, ImageThumbnailBox> = {
        let cache = NSCache<NSString, ImageThumbnailBox>()
        cache.countLimit = 256
        cache.totalCostLimit = 128 * 1_024 * 1_024
        return cache
    }()
    private static let directoryURL: URL? = {
        guard let root = FileManager.default.urls(
            for: .cachesDirectory,
            in: .userDomainMask
        ).first else {
            return nil
        }
        let bundleDirectory = root.appendingPathComponent(
            Bundle.main.bundleIdentifier ?? "fyi.seiza.mac",
            isDirectory: true
        )
        let directory = bundleDirectory.appendingPathComponent(
            "Thumbnails",
            isDirectory: true
        )
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }()

    static func memoryImage(
        for url: URL,
        processing: FITSImageProcessingConfiguration? = nil
    ) -> CGImage? {
        let processing = processing ?? SeizaCore.initialProcessing(for: url)
        return memory.object(
            forKey: cacheKey(
                for: url,
                processing: processing
            ) as NSString
        )?.image
    }

    static func load(
        for url: URL,
        processing: FITSImageProcessingConfiguration? = nil,
        completion: @escaping (CGImage?) -> Void
    ) {
        let processing = processing ?? SeizaCore.initialProcessing(for: url)
        let key = cacheKey(for: url, processing: processing)
        if let image = memory.object(forKey: key as NSString)?.image {
            completion(image)
            return
        }
        guard let fileURL = cacheFileURL(forKey: key) else {
            completion(nil)
            return
        }

        ioQueue.async {
            guard
                let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
                let image = CGImageSourceCreateImageAtIndex(
                    source, 0, [kCGImageSourceShouldCacheImmediately as String: true] as CFDictionary
                )
            else {
                try? FileManager.default.removeItem(at: fileURL)
                completion(nil)
                return
            }
            memory.setObject(
                ImageThumbnailBox(image),
                forKey: key as NSString,
                cost: image.bytesPerRow * image.height
            )
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()],
                ofItemAtPath: fileURL.path
            )
            completion(image)
        }
    }

    static func loadOrRender(
        for url: URL,
        processing: FITSImageProcessingConfiguration? = nil,
        completion: @escaping (CGImage?) -> Void
    ) {
        // The default recipe requires reading the source header. Keep that
        // read off the UI thread even when the final result is cached.
        ioQueue.async {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let processing = processing ?? SeizaCore.initialProcessing(for: url)
            load(for: url, processing: processing) { cached in
                if let cached {
                    OperationQueue.main.addOperation { completion(cached) }
                } else {
                    ImageRenderQueue.renderThumbnail(url: url, processing: processing, completion: completion)
                }
            }
        }
    }

    static func prefetch(
        _ urls: [URL],
        processing: FITSImageProcessingConfiguration? = nil
    ) {
        for url in urls {
            loadOrRender(for: url, processing: processing) { _ in }
        }
    }

    @discardableResult
    static func storeThumbnail(
        from image: CGImage,
        for url: URL,
        processing: FITSImageProcessingConfiguration? = nil
    ) -> CGImage {
        let processing = processing ?? SeizaCore.initialProcessing(for: url)
        let thumbnail = resized(image, maximumDimension: maximumDimension)
        let key = cacheKey(for: url, processing: processing)
        memory.setObject(
            ImageThumbnailBox(thumbnail),
            forKey: key as NSString,
            cost: thumbnail.bytesPerRow * thumbnail.height
        )
        guard let fileURL = cacheFileURL(forKey: key) else { return thumbnail }

        ioQueue.async {
            let alreadyCached = FileManager.default.fileExists(atPath: fileURL.path)
            let data = NSMutableData()
            guard
                let destination = CGImageDestinationCreateWithData(
                    data,
                    UTType.png.identifier as CFString,
                    1,
                    nil
                )
            else {
                return
            }
            CGImageDestinationAddImage(destination, thumbnail, nil)
            guard CGImageDestinationFinalize(destination) else { return }
            try? (data as Data).write(to: fileURL, options: .atomic)
            if !alreadyCached {
                pruneDiskCache()
            }
        }
        return thumbnail
    }

    private static func resized(
        _ image: CGImage,
        maximumDimension: Int
    ) -> CGImage {
        let longestSide = max(image.width, image.height)
        guard longestSide > maximumDimension else { return image }

        let scale = CGFloat(maximumDimension) / CGFloat(longestSide)
        let width = max(Int((CGFloat(image.width) * scale).rounded()), 1)
        let height = max(Int((CGFloat(image.height) * scale).rounded()), 1)
        guard
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            return image
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private static func cacheKey(
        for url: URL,
        processing: FITSImageProcessingConfiguration
    ) -> String {
        // Do not read source metadata here. This runs for each memory, disk,
        // and render lookup, and a source may sit on a slow network share.
        // A full render overwrites the path-based thumbnail with current data.
        let signature = [
            "thumbnail-cache-v4",
            "core:\(SeizaCore.version)",
            url.standardizedFileURL.path,
            "astronomy-processing:\(processing.cacheIdentifier)",
        ].joined(separator: "\n")
        let digest = SHA256.hash(data: Data(signature.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func cacheFileURL(forKey key: String) -> URL? {
        directoryURL?
            .appendingPathComponent(key, isDirectory: false)
            .appendingPathExtension("png")
    }

    private static func pruneDiskCache() {
        guard let directoryURL else { return }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        var entries = files.compactMap { file -> (URL, Int, Date)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else {
                return nil
            }
            return (
                file,
                values.fileSize ?? 0,
                values.contentModificationDate ?? .distantPast
            )
        }
        var totalSize = entries.reduce(0) { $0 + $1.1 }
        guard totalSize > diskLimit else { return }

        entries.sort { $0.2 < $1.2 }
        for entry in entries where totalSize > diskTarget {
            if (try? FileManager.default.removeItem(at: entry.0)) != nil {
                totalSize -= entry.1
            }
        }
    }
}

enum ImageRenderQueue {
    typealias ThumbnailCompletion = (CGImage?) -> Void
    struct FullFrame {
        let rendered: RenderedImage
        let stamp: SkySourceStamp?
    }

    typealias FullCompletion = (Result<FullFrame, Error>) -> Void

    private enum JobKind {
        case thumbnail
        case full
    }

    private struct Job {
        let id = UUID()
        let kind: JobKind
        var thumbnailCompletions: [ThumbnailCompletion] = []
        var fullCompletions: [FullCompletion] = []
    }

    private static let thumbnailOperations: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "fyi.seiza.mac.thumbnail-rendering"
        queue.qualityOfService = .utility
        // Keep speculative reads from flooding network shares.
        queue.maxConcurrentOperationCount = 2
        return queue
    }()
    private static let fullOperations: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "fyi.seiza.mac.full-rendering"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()
    private static let thumbnailSuspensionLock = NSLock()
    private static var thumbnailSuspensionCount = 0
    private static let stateQueue = DispatchQueue(
        label: "fyi.seiza.mac.rendering.state"
    )
    private static var jobs: [String: Job] = [:]

    static func suspendThumbnailWork() {
        thumbnailSuspensionLock.withLock {
            thumbnailSuspensionCount += 1
            thumbnailOperations.isSuspended = true
        }
    }

    static func resumeThumbnailWork() {
        thumbnailSuspensionLock.withLock {
            thumbnailSuspensionCount = max(thumbnailSuspensionCount - 1, 0)
            thumbnailOperations.isSuspended = thumbnailSuspensionCount > 0
        }
    }

    static func renderThumbnail(
        url: URL,
        processing: FITSImageProcessingConfiguration? = nil,
        completion: @escaping ThumbnailCompletion
    ) {
        let processing = processing ?? SeizaCore.initialProcessing(for: url)
        let key = jobKey(for: url, processing: processing)
        let jobID = stateQueue.sync { () -> UUID? in
            if jobs[key] != nil {
                jobs[key]?.thumbnailCompletions.append(completion)
                return nil
            }
            let job = Job(kind: .thumbnail, thumbnailCompletions: [completion])
            jobs[key] = job
            return job.id
        }
        guard let jobID else { return }
        thumbnailOperations.addOperation {
            guard stateQueue.sync(execute: { jobs[key]?.id == jobID }) else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            let thumbnail = try? SeizaCore.render(
                url: url,
                maxDimension: UInt32(ImageThumbnailCache.maximumDimension),
                processing: processing
            ).image
            let callbacks = stateQueue.sync { () -> [ThumbnailCompletion] in
                // An interactive load may have taken over the waiters while
                // this render was running. Its pixels now own the cache entry.
                guard jobs[key]?.id == jobID else { return [] }
                if let thumbnail {
                    ImageThumbnailCache.storeThumbnail(from: thumbnail, for: url, processing: processing)
                }
                return jobs.removeValue(forKey: key)?.thumbnailCompletions ?? []
            }
            OperationQueue.main.addOperation {
                callbacks.forEach { $0(thumbnail) }
            }
        }
    }

    static func renderFull(
        url: URL,
        processing: FITSImageProcessingConfiguration,
        reusing previous: PreviousImageCache.Frame? = nil,
        completion: @escaping FullCompletion
    ) {
        if let previous {
            fullOperations.addOperation {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                if previous.matches(url: url, processing: processing, stamp: try? SkySourceStamp.capture(url)) {
                    let frame = FullFrame(rendered: previous.rendered, stamp: previous.stamp)
                    OperationQueue.main.addOperation { completion(.success(frame)) }
                } else {
                    renderFull(url: url, processing: processing, completion: completion)
                }
            }
            return
        }
        let key = jobKey(for: url, processing: processing)
        let shouldSchedule = stateQueue.sync {
            if jobs[key]?.kind == .full {
                jobs[key]?.fullCompletions.append(completion)
                return false
            }
            // The full-size request can start even while thumbnail work is
            // suspended. Its thumbnail also satisfies the existing waiters.
            jobs[key] = Job(
                kind: .full,
                thumbnailCompletions: jobs[key]?.thumbnailCompletions ?? [],
                fullCompletions: [completion]
            )
            return true
        }
        guard shouldSchedule else { return }
        fullOperations.addOperation {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            let result = Result {
                let stamp = processing.ai == nil ? try? SkySourceStamp.capture(url) : nil
                let rendered = try SeizaCore.render(url: url, processing: processing)
                let validatedStamp = stamp.flatMap { before in
                    (try? SkySourceStamp.capture(url)) == before ? before : nil
                }
                return FullFrame(rendered: rendered, stamp: validatedStamp)
            }
            let thumbnail = try? result.map {
                ImageThumbnailCache.storeThumbnail(from: $0.rendered.image, for: url, processing: processing)
            }.get()
            let callbacks = stateQueue.sync { jobs.removeValue(forKey: key) }
            if case .failure = result, let callbacks {
                // A smaller render can still succeed when a full frame fails.
                for waiting in callbacks.thumbnailCompletions {
                    renderThumbnail(url: url, processing: processing, completion: waiting)
                }
            }
            OperationQueue.main.addOperation {
                if let thumbnail {
                    callbacks?.thumbnailCompletions.forEach { $0(thumbnail) }
                }
                callbacks?.fullCompletions.forEach { $0(result) }
            }
        }
    }

    private static func jobKey(
        for url: URL,
        processing: FITSImageProcessingConfiguration
    ) -> String {
        "\(url.standardizedFileURL.path)\n\(processing.cacheIdentifier)"
    }
}

/// Main-queue scheduling for the serial preview worker. Stretch edits can show
/// an in-progress responsive pass, then refine the newest edit at full size.
final class LatestImagePreviewRenderer {
    enum Pass: Equatable {
        case responsive
        case fullResolution
    }

    typealias Completion = (Pass, Result<RenderedImage, Error>) -> Void

    private let operations: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "fyi.seiza.mac.processing-preview"
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private var interactive = false
    private var renderingResponsive = false
    private var pendingResponsive: ImagePreviewOperation?
    private var fullResolution: ImagePreviewOperation?
    private var responsiveWake: DispatchWorkItem?
    private var settleWake: DispatchWorkItem?
    private var settled = false
    private var nextResponsiveTime: TimeInterval = 0
    private var flushResponsive = false

    func render(
        url: URL,
        responsiveProcessing: FITSImageProcessingConfiguration,
        fullResolutionProcessing: FITSImageProcessingConfiguration,
        plan: ImagePreviewRenderPlan,
        immediate: Bool,
        progress: @escaping (String) -> Void = { _ in },
        completion: @escaping Completion
    ) {
        if !immediate || !interactive { cancel() }
        interactive = immediate
        fullResolution?.cancel()
        settleWake?.cancel()
        let refinement = ImagePreviewOperation(
            url: url, processing: fullResolutionProcessing,
            maxDimension: 0, pass: .fullResolution, progress: progress, completion: completion
        )
        fullResolution = refinement
        settled = false

        if immediate {
            pendingResponsive = ImagePreviewOperation(
                url: url, processing: responsiveProcessing,
                maxDimension: UInt32(ImagePreviewRenderPlan.baselineMaxDimension), pass: .responsive,
                progress: progress
            ) { [weak self] pass, result in
                guard let self else { return }
                completion(pass, result)
                self.renderingResponsive = false
                let done = ProcessInfo.processInfo.systemUptime
                self.nextResponsiveTime = self.flushResponsive ? 0 : done + Self.restInterval(
                    renderTime: done - self.responsiveStartedAt,
                    processorCount: ProcessInfo.processInfo.activeProcessorCount
                )
                self.drain()
            }
            drain()
        }
        let wake = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.settleWake = nil
            self.settled = true
            if immediate {
                self.drain()
            } else {
                if plan.needsFullResolutionRefinement {
                    self.operations.addOperation(ImagePreviewOperation(
                        url: url, processing: responsiveProcessing,
                        maxDimension: plan.responsiveMaxDimension, pass: .responsive,
                        progress: progress, completion: completion
                    ))
                }
                self.operations.addOperation(refinement)
            }
        }
        settleWake = wake
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(140), execute: wake)
    }

    private var responsiveStartedAt: TimeInterval = 0

    static func restInterval(renderTime: TimeInterval, processorCount: Int) -> TimeInterval {
        if processorCount <= 4 { return min(max(renderTime * 1.5, 0.045), 0.075) }
        return renderTime >= 0.030 ? min(renderTime, 0.060) : 0
    }

    func finishDrag() {
        guard interactive else { return }
        nextResponsiveTime = 0
        flushResponsive = renderingResponsive
        responsiveWake?.cancel()
        responsiveWake = nil
        drain()
    }

    private func drain() {
        guard !renderingResponsive else { return }
        if let pending = pendingResponsive {
            let remaining = nextResponsiveTime - ProcessInfo.processInfo.systemUptime
            if remaining > 0 {
                guard responsiveWake == nil else { return }
                let wake = DispatchWorkItem { [weak self] in
                    self?.responsiveWake = nil
                    self?.drain()
                }
                responsiveWake = wake
                DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: wake)
                return
            }
            pendingResponsive = nil
            flushResponsive = false
            renderingResponsive = true
            responsiveStartedAt = ProcessInfo.processInfo.systemUptime
            operations.addOperation(pending)
        } else if settled, let fullResolution {
            // Keep the reference so the next edit can cancel this refinement.
            settled = false
            operations.addOperation(fullResolution)
        }
    }

    func cancel() {
        operations.cancelAllOperations()
        responsiveWake?.cancel()
        settleWake?.cancel()
        responsiveWake = nil
        settleWake = nil
        pendingResponsive = nil
        fullResolution = nil
        interactive = false
        renderingResponsive = false
        settled = false
        nextResponsiveTime = 0
        flushResponsive = false
    }
}

private final class ImagePreviewOperation: Operation, @unchecked Sendable {
    private let url: URL
    private let processing: FITSImageProcessingConfiguration
    private let maxDimension: UInt32
    private let pass: LatestImagePreviewRenderer.Pass
    private let completion: LatestImagePreviewRenderer.Completion

    init(
        url: URL,
        processing: FITSImageProcessingConfiguration,
        maxDimension: UInt32,
        pass: LatestImagePreviewRenderer.Pass, progress: @escaping (String) -> Void,
        completion: @escaping LatestImagePreviewRenderer.Completion
    ) {
        cancellation = AICancellation(progress: progress)
        self.url = url
        self.processing = processing
        self.maxDimension = maxDimension
        self.pass = pass
        self.completion = completion
    }

    private let cancellation: AICancellation

    override func cancel() {
        super.cancel()
        cancellation.cancel()
    }

    override func main() {
        guard !isCancelled else { return }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let result = Result {
            try SeizaCore.render(
                url: url,
                maxDimension: maxDimension,
                processing: processing,
                cancel: cancellation
            )
        }
        guard !isCancelled else { return }
        OperationQueue.main.addOperation { [self] in
            guard !isCancelled else { return }
            self.completion(pass, result)
        }
    }
}
