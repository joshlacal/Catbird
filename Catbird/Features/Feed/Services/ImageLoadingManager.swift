//
//  ImageLoadingManager.swift
//  Catbird
//
//  Created by Josh LaCalamito on 6/30/24.
//

import Foundation
import Nuke
import NukeUI
import os
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// A manager class for efficient image loading and prefetching
actor ImageLoadingManager {
    // MARK: - Properties

    /// Shared singleton instance
    static let shared = ImageLoadingManager()

    /// Prefetcher for raw URLs (disk cache only so full-res bitmaps never evict resized display images).
    private let diskPrefetcher: ImagePrefetcher

    /// Prefetcher for sized `ImageRequest`s carrying resize/thumbnail options, warming memory cache
    /// off the main thread so cells hit `pipeline.cache[request]` synchronously on frame 0.
    private let memoryPrefetcher: ImagePrefetcher

    /// The configured image pipeline
    nonisolated let pipeline: ImagePipeline

    // MARK: - Initialization

    private init() {
        let configuredPipeline = Self.createConfiguredPipeline()
        pipeline = configuredPipeline

        let disk = ImagePrefetcher(pipeline: configuredPipeline, destination: .diskCache, maxConcurrentRequestCount: 2)
        disk.priority = .veryLow
        diskPrefetcher = disk

        let memory = ImagePrefetcher(pipeline: configuredPipeline, destination: .memoryCache, maxConcurrentRequestCount: 2)
        memory.priority = .low
        memoryPrefetcher = memory
    }

    // MARK: - Synchronous Cache Lookup

    /// Synchronously probes Nuke's in-memory decoded bitmap cache without actor hops or Task spawns.
    nonisolated static func cachedImage(for request: ImageRequest?) -> PlatformImage? {
        guard let request else { return nil }
        guard let container = shared.pipeline.cache[request], !container.isPreview else { return nil }
        return container.image
    }

    // MARK: - Public Methods

    /// Start prefetching images for the given URLs into disk cache.
    func startPrefetching(urls: [URL]) {
        guard !urls.isEmpty else { return }
        diskPrefetcher.startPrefetching(with: urls)
    }

    /// Start prefetching images for the given configured image requests.
    /// Sized requests warm memory cache; unsized requests warm disk cache only.
    func startPrefetching(requests: [ImageRequest]) {
        guard !requests.isEmpty else { return }

        var sized: [ImageRequest] = []
        var raw: [ImageRequest] = []
        for req in requests {
            if !req.processors.isEmpty || req.userInfo[.thumbnailKey] != nil {
                sized.append(req)
            } else {
                raw.append(req)
            }
        }
        if !sized.isEmpty {
            memoryPrefetcher.startPrefetching(with: sized)
        }
        if !raw.isEmpty {
            diskPrefetcher.startPrefetching(with: raw)
        }
    }

    /// Alias for startPrefetching for compatibility
    func prefetchImages(urls: [URL]) {
        startPrefetching(urls: urls)
    }

    /// Stop prefetching images for the given URLs
    func stopPrefetching(urls: [URL]) {
        guard !urls.isEmpty else { return }
        diskPrefetcher.stopPrefetching(with: urls)
    }

    /// Stop prefetching images for the given image requests
    func stopPrefetching(requests: [ImageRequest]) {
        guard !requests.isEmpty else { return }
        memoryPrefetcher.stopPrefetching(with: requests)
        diskPrefetcher.stopPrefetching(with: requests)
    }

    /// Clear all prefetched images
    func clearAllPrefetchedImages() {
        memoryPrefetcher.stopPrefetching()
        diskPrefetcher.stopPrefetching()
        pipeline.cache.removeAll(caches: [.memory])
    }

    /// Prefetch images from an embed
    func prefetchImages(for embed: Any) async {
        let urls: [URL] = []
        if !urls.isEmpty {
            startPrefetching(urls: urls)
        }
    }

    // MARK: - Private Methods

    /// Create and configure an optimized image pipeline with background decompression
    private static func createConfiguredPipeline() -> ImagePipeline {
        var config = ImagePipeline.Configuration()

        let physicalMemory = ProcessInfo.processInfo.physicalMemory
        let memoryLimitBytes = physicalMemory > 4_000_000_000 ? 150 * 1024 * 1024 : 100 * 1024 * 1024
        let imageCache = ImageCache(costLimit: memoryLimitBytes, countLimit: 800)
        config.imageCache = imageCache

        let diskCache = try? DataCache(name: "blue.catbird.ImageCache")
        diskCache?.sizeLimit = 1024 * 1024 * 300
        config.dataCache = diskCache

        config.isProgressiveDecodingEnabled = false

        let sessionConfig = URLSessionConfiguration.default
        sessionConfig.urlCache = nil
        config.dataLoader = DataLoader(configuration: sessionConfig)
        config.dataCachePolicy = .storeOriginalData
        config.isTaskCoalescingEnabled = true

        let decodingQueue = OperationQueue()
        decodingQueue.name = "blue.catbird.nuke.decoding"
        decodingQueue.qualityOfService = .userInitiated
        decodingQueue.maxConcurrentOperationCount = 2
        config.imageDecodingQueue = decodingQueue

        let encodingQueue = OperationQueue()
        encodingQueue.name = "blue.catbird.nuke.encoding"
        encodingQueue.qualityOfService = .utility
        encodingQueue.maxConcurrentOperationCount = 1
        config.imageEncodingQueue = encodingQueue

        let processingQueue = OperationQueue()
        processingQueue.name = "blue.catbird.nuke.processing"
        processingQueue.qualityOfService = .userInitiated
        processingQueue.maxConcurrentOperationCount = 2
        config.imageProcessingQueue = processingQueue

        // Force bitmap decompression off the main thread at `.utility` QoS so CoreAnimation
        // never decodes JPEGs/WebPs during an 8.33ms 120Hz commit and decompression never
        // preempts main-thread frame rendering or `.userInitiated` row preparation.
        #if canImport(UIKit)
        config.isDecompressionEnabled = true
        #if os(iOS) || os(tvOS) || os(visionOS)
        config.isUsingPrepareForDisplay = true
        #endif
        let decompressionQueue = OperationQueue()
        decompressionQueue.name = "blue.catbird.nuke.decompression"
        decompressionQueue.qualityOfService = .utility
        decompressionQueue.maxConcurrentOperationCount = 2
        config.imageDecompressingQueue = decompressionQueue
        #endif

        config.isStoringPreviewsInMemoryCache = true
        config.isRateLimiterEnabled = true

        let defaultMakeDecoder = config.makeImageDecoder
        config.makeImageDecoder = { context in
            guard let base = defaultMakeDecoder(context) else { return nil }
            let isThumbnail = context.request.userInfo[.thumbnailKey] != nil
            return SignpostingImageDecoder(base: base, prepareThumbnailForDisplay: isThumbnail)
        }

        return ImagePipeline(configuration: config)
    }
}

/// Wraps Nuke's active decoder with a zero-PII `os_signpost` interval so Instruments tracks
/// off-main image decode and ImageIO thumbnail downsampling alongside row configuration and layout.
/// For `.thumbnailKey` requests (which Nuke marks `.isThumbnailKey` and skips on `imageDecompressingQueue`),
/// prepares the downsampled bitmap for display off the main thread via `UIImage.preparingForDisplay()`
/// so CoreAnimation never performs `CGSImageData DepthMismatch` pixel conversion during commits.
private struct SignpostingImageDecoder: ImageDecoding {
    private let base: any ImageDecoding
    private let prepareThumbnailForDisplay: Bool

    init(base: any ImageDecoding, prepareThumbnailForDisplay: Bool = false) {
        self.base = base
        self.prepareThumbnailForDisplay = prepareThumbnailForDisplay
    }

    var isAsynchronous: Bool { base.isAsynchronous }

    func decode(_ data: Data) throws -> ImageContainer {
        let interval = PerformanceSignposts.beginInterval("FeedImageDecode")
        defer { PerformanceSignposts.endInterval("FeedImageDecode", interval) }
        var container = try base.decode(data)
        #if os(iOS) || os(tvOS) || os(visionOS)
        if prepareThumbnailForDisplay, !container.isPreview,
           let prepared = container.image.preparingForDisplay() {
            container.image = prepared
        }
        #endif
        return container
    }

    func decodePartiallyDownloadedData(_ data: Data) -> ImageContainer? {
        let interval = PerformanceSignposts.beginInterval("FeedImageDecode")
        defer { PerformanceSignposts.endInterval("FeedImageDecode", interval) }
        return base.decodePartiallyDownloadedData(data)
    }
}

// MARK: - Image Processing Helpers

extension ImageLoadingManager {
    private static func normalizedTargetSize(_ targetSize: CGSize) -> CGSize {
        let safeWidth = max(1, min(4000, targetSize.width.rounded(.toNearestOrAwayFromZero)))
        let safeHeight = max(1, min(4000, targetSize.height.rounded(.toNearestOrAwayFromZero)))
        return CGSize(width: safeWidth, height: safeHeight)
    }

    /// Create optimized processors for the given target size
    static func processors(
        for targetSize: CGSize,
        contentMode: ImageProcessingOptions.ContentMode = .aspectFill
    ) -> [any ImageProcessing] {
        let safeSize = normalizedTargetSize(targetSize)
        return [
            ImageProcessors.Resize(size: safeSize, contentMode: contentMode, crop: false, upscale: false)
        ]
    }

    /// Create a request with ImageIO thumbnail decoding directly at the target display size,
    /// avoiding full decode and redraw on the processing queue.
    static func thumbnailRequest(
        for url: URL,
        targetSize: CGSize,
        contentMode: ImageProcessingOptions.ContentMode = .aspectFill
    ) -> ImageRequest {
        let safeSize = normalizedTargetSize(targetSize)
        var options = ImageRequest.ThumbnailOptions(size: safeSize, unit: .points, contentMode: contentMode)
        #if os(iOS) || os(tvOS) || os(visionOS)
        // Defer immediate 24-bit ImageIO raster caching so `SignpostingImageDecoder` decodes directly
        // into the hardware-aligned display buffer via `preparingForDisplay()` without double allocation.
        options.shouldCacheImmediately = false
        #endif
        let area = safeSize.width * safeSize.height
        let priority: ImageRequest.Priority
        if area < 100_000 {
            priority = .high
        } else if area < 500_000 {
            priority = .normal
        } else {
            priority = .low
        }

        return ImageRequest(
            url: url,
            priority: priority,
            userInfo: [.thumbnailKey: options]
        )
    }

    /// Create a request with optimized caching key for the given size
    static func imageRequest(for url: URL, targetSize: CGSize) -> ImageRequest {
        let safeSize = normalizedTargetSize(targetSize)
        let area = safeSize.width * safeSize.height
        let priority: ImageRequest.Priority
        if area < 100_000 {
            priority = .high
        } else if area < 500_000 {
            priority = .normal
        } else {
            priority = .low
        }
        return ImageRequest(
            url: url,
            processors: processors(for: safeSize),
            priority: priority
        )
    }
}
