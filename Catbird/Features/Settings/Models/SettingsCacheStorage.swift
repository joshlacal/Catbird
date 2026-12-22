import Foundation
import Nuke
import WebKit

/// Snapshot of on-device disk space used by Catbird's reclaimable image and web caches.
struct SettingsCacheUsage: Equatable, Sendable {
  let imageCacheBytes: Int64
  let webCacheBytes: Int64

  var totalBytes: Int64 {
    imageCacheBytes + webCacheBytes
  }

  static let zero = SettingsCacheUsage(imageCacheBytes: 0, webCacheBytes: 0)
}

/// Measures and clears Catbird's on-device image (`Nuke.DataCache`) and web (`URLCache` + WebKit) caches.
enum SettingsCacheStorage {
  static let defaultImageCacheDirectoryName = "blue.catbird.ImageCache"

  /// Formats a byte count using Apple's localized file-size `ByteCountFormatter`.
  static func formatByteCount(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
    formatter.includesUnit = true
    formatter.isAdaptive = true
    return formatter.string(fromByteCount: max(0, bytes))
  }

  /// Calculates total allocated disk bytes for regular files recursively inside `url`.
  static func directorySize(at url: URL, fileManager: FileManager = .default) -> Int64 {
    let standardized = url.standardizedFileURL.resolvingSymlinksInPath()
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: standardized.path, isDirectory: &isDirectory) else {
      return 0
    }
    if !isDirectory.boolValue {
      return regularFileDiskSize(at: standardized)
    }

    let keys: [URLResourceKey] = [
      .isRegularFileKey,
      .totalFileAllocatedSizeKey,
      .fileAllocatedSizeKey,
      .fileSizeKey,
    ]
    guard let enumerator = fileManager.enumerator(
      at: standardized,
      includingPropertiesForKeys: keys,
      options: [.skipsPackageDescendants]
    ) else {
      return 0
    }

    var total: Int64 = 0
    for case let fileURL as URL in enumerator {
      total += regularFileDiskSize(at: fileURL)
    }
    return total
  }

  /// Sums directory sizes across `urls` while deduplicating identical and nested paths so bytes are never double-counted.
  static func totalDirectorySize(at urls: [URL], fileManager: FileManager = .default) -> Int64 {
    let disjointRoots = deduplicatedRootDirectories(urls)
    return disjointRoots.reduce(Int64(0)) { partial, root in
      partial + directorySize(at: root, fileManager: fileManager)
    }
  }

  /// Canonicalizes and removes duplicate or child directories already covered by an ancestor directory.
  static func deduplicatedRootDirectories(_ urls: [URL]) -> [URL] {
    let canonical = urls.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
    let sorted = canonical.sorted { lhs, rhs in
      let leftComponents = lhs.pathComponents.count
      let rightComponents = rhs.pathComponents.count
      if leftComponents != rightComponents {
        return leftComponents < rightComponents
      }
      return lhs.path < rhs.path
    }

    var roots: [URL] = []
    for candidate in sorted {
      let candidatePath = candidate.path
      let isCovered = roots.contains { existing in
        let existingPath = existing.path
        if candidatePath == existingPath {
          return true
        }
        let prefix = existingPath.hasSuffix("/") ? existingPath : existingPath + "/"
        return candidatePath.hasPrefix(prefix)
      }
      if !isCovered {
        roots.append(candidate)
      }
    }
    return roots
  }

  /// Computes live on-device image and web cache disk usage off the main actor.
  static func measureCurrentUsage(flushPendingImageWrites: Bool = false) async -> SettingsCacheUsage {
    let dataCaches = activeImageDataCaches()
    let imageDirs = imageCacheDirectories(for: dataCaches)
    let webKitDirs = webKitCacheDirectories()

    return await Task.detached(priority: .utility) {
      if flushPendingImageWrites {
        for cache in dataCaches {
          await cache.flush()
        }
      }
      let imageBytes = totalDirectorySize(at: imageDirs)
      let webKitBytes = totalDirectorySize(at: webKitDirs)
      let urlCacheBytes = Int64(max(0, URLCache.shared.currentDiskUsage))
      return SettingsCacheUsage(
        imageCacheBytes: imageBytes,
        webCacheBytes: urlCacheBytes + webKitBytes
      )
    }.value
  }

  /// Clears Nuke memory/disk image caches, `URLCache.shared`, and WebKit caches, then returns fresh post-clear disk usage.
  static func clearAllCaches() async -> SettingsCacheUsage {
    let sharedPipeline = ImagePipeline.shared
    let managedPipeline = ImageLoadingManager.shared.pipeline
    let dataCaches = activeImageDataCaches()

    sharedPipeline.cache.removeAll()
    if managedPipeline !== sharedPipeline {
      managedPipeline.cache.removeAll()
    }

    await Task.detached(priority: .utility) {
      for cache in dataCaches {
        cache.removeAll()
        await cache.flush()
      }
      URLCache.shared.removeAllCachedResponses()
    }.value

    await clearWebKitCache()
    return await measureCurrentUsage(flushPendingImageWrites: true)
  }

  // MARK: - Private Helpers

  private static func regularFileDiskSize(at url: URL) -> Int64 {
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey,
      .totalFileAllocatedSizeKey,
      .fileAllocatedSizeKey,
      .fileSizeKey,
    ]
    guard let values = try? url.resourceValues(forKeys: keys),
          values.isRegularFile == true else {
      return 0
    }
    let size = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
    return Int64(max(0, size))
  }

  private static func activeImageDataCaches() -> [DataCache] {
    var seenPaths = Set<String>()
    var caches: [DataCache] = []
    let candidates: [DataCache?] = [
      ImagePipeline.shared.configuration.dataCache as? DataCache,
      ImageLoadingManager.shared.pipeline.configuration.dataCache as? DataCache,
    ]
    for case let cache? in candidates {
      let key = cache.path.standardizedFileURL.resolvingSymlinksInPath().path
      if seenPaths.insert(key).inserted {
        caches.append(cache)
      }
    }
    return caches
  }

  private static func imageCacheDirectories(
    for dataCaches: [DataCache],
    fileManager: FileManager = .default
  ) -> [URL] {
    var urls = dataCaches.map(\.path)
    if let cachesDir = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first {
      urls.append(cachesDir.appendingPathComponent(defaultImageCacheDirectoryName, isDirectory: true))
    }
    return urls
  }

  static func webKitCacheDirectories(
    fileManager: FileManager = .default,
    bundleIdentifier: String? = Bundle.main.bundleIdentifier
  ) -> [URL] {
    guard let cachesDir = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
      return []
    }
    var urls: [URL] = [
      cachesDir.appendingPathComponent("WebKit", isDirectory: true),
    ]
    if let bundleIdentifier, !bundleIdentifier.isEmpty {
      urls.append(
        cachesDir
          .appendingPathComponent(bundleIdentifier, isDirectory: true)
          .appendingPathComponent("WebKit", isDirectory: true)
      )
    }
    if let children = try? fileManager.contentsOfDirectory(
      at: cachesDir,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) {
      for child in children where child.lastPathComponent.hasPrefix("com.apple.WebKit") {
        urls.append(child)
      }
    }
    return urls
  }

  @MainActor
  private static func clearWebKitCache() async {
    await WKWebsiteDataStore.default().removeData(
      ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache],
      modifiedSince: .distantPast
    )
  }
}
