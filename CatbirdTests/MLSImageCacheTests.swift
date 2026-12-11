import Testing
import Foundation
import CoreGraphics
import CatbirdMLSCore
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
@testable import Catbird

@Suite("MLS Image Cache Tests", .serialized)
struct MLSImageCacheTests {

  private func createTestImageData(width: Int, height: Int) -> Data {
    #if os(iOS)
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
    let image = renderer.image { ctx in
      ctx.cgContext.setFillColor(UIColor.systemBlue.cgColor)
      ctx.cgContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    return image.pngData()!
    #else
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .calibratedRGB,
      bytesPerRow: 0, bitsPerPixel: 0
    )!
    return rep.representation(using: .png, properties: [:])!
    #endif
  }

  @Test("MLSImageCache decodes a bounded thumbnail and retrieves the original")
  func testMLSImageCacheThumbnailTier() async {
    let cache = MLSImageCache.shared
    let userDID = "did:plc:user_\(UUID().uuidString)"
    let blobID = "blob_large_\(UUID().uuidString)"

    // 1. Create a 400x400 image
    let largeImageData = createTestImageData(width: 400, height: 400)
    await cache.put(blobId: blobID, userDID: userDID, imageData: largeImageData)

    // 2. Request a 100px max thumbnail
    let thumbnail = await cache.getThumbnail(blobId: blobID, userDID: userDID, maxPixelSize: 100)
    #expect(thumbnail != nil)

    if let thumb = thumbnail {
      #if os(iOS)
      let width = thumb.size.width * thumb.scale
      let height = thumb.size.height * thumb.scale
      #else
      let width = thumb.size.width
      let height = thumb.size.height
      #endif
      #expect(width <= 100.0)
      #expect(height <= 100.0)
    }

    // Request full-resolution original from disk
    let original = await cache.getOriginal(blobId: blobID, userDID: userDID)
    #expect(original != nil)
    if let orig = original {
      #if os(iOS)
      let origWidth = orig.size.width * orig.scale
      let origHeight = orig.size.height * orig.scale
      #else
      let origWidth = orig.size.width
      let origHeight = orig.size.height
      #endif
      #expect(origWidth >= 400.0)
      #expect(origHeight >= 400.0)
    }

    await cache.purge(for: userDID)
  }

  @Test("MLSImageCache produces downsampled thumbnail from known bytes without disk source")
  func testMLSImageCacheThumbnailFromKnownBytes() async {
    let cache = MLSImageCache.shared
    let userDID = "did:plc:known_bytes_\(UUID().uuidString)"
    let blobID = "blob_known_\(UUID().uuidString)"

    // 1. Prepare raw image data without saving to disk cache
    let imageData = createTestImageData(width: 300, height: 300)

    // Verify disk has no data for this blob
    let diskDataBefore = await cache.getOriginalData(blobId: blobID, userDID: userDID)
    #expect(diskDataBefore == nil)

    // 2. Decode thumbnail by passing knownData directly
    let thumbnail = await cache.getThumbnail(
      blobId: blobID,
      userDID: userDID,
      maxPixelSize: 100,
      knownData: imageData
    )
    #expect(thumbnail != nil)

    if let thumb = thumbnail {
      #if os(iOS)
      let width = thumb.size.width * thumb.scale
      let height = thumb.size.height * thumb.scale
      #else
      let width = thumb.size.width
      let height = thumb.size.height
      #endif
      #expect(width <= 100.0)
      #expect(height <= 100.0)
    }

    // 3. Verify disk remains empty (thumbnail was created purely in-memory from known bytes)
    let diskOriginal = await cache.getOriginal(blobId: blobID, userDID: userDID)
    #expect(diskOriginal == nil)

    // 4. Verify subsequent lookup hits in-memory tier without passing knownData or disk source
    let memoryCached = await cache.getThumbnail(
      blobId: blobID,
      userDID: userDID,
      maxPixelSize: 100
    )
    #expect(memoryCached != nil)

    await cache.purge(for: userDID)
  }

  @Test("MLSImageCache purge clears both memory and disk tiers")
  func testMLSImageCachePurge() async {
    let cache = MLSImageCache.shared
    let userDID = "did:plc:purge_user_\(UUID().uuidString)"
    let blobID = "blob_purge_\(UUID().uuidString)"

    let testData = createTestImageData(width: 200, height: 200)
    await cache.put(blobId: blobID, userDID: userDID, imageData: testData)

    // Warm memory cache
    _ = await cache.getThumbnail(blobId: blobID, userDID: userDID, maxPixelSize: 80)

    let beforePurge = await cache.revision(for: userDID)
    await cache.purge(for: userDID)
    let staleWriteAccepted = await cache.put(
      blobId: blobID, userDID: userDID, imageData: testData, expectedRevision: beforePurge
    )
    #expect(!staleWriteAccepted)
    let staleThumbnail = await cache.getThumbnail(
      blobId: blobID, userDID: userDID, maxPixelSize: 80, knownData: testData, expectedRevision: beforePurge
    )
    #expect(staleThumbnail == nil)

    // Both thumbnail and original must be nil
    let thumbAfterPurge = await cache.getThumbnail(blobId: blobID, userDID: userDID, maxPixelSize: 80)
    let origAfterPurge = await cache.getOriginal(blobId: blobID, userDID: userDID)

    #expect(thumbAfterPurge == nil)
    #expect(origAfterPurge == nil)
  }

#if os(iOS)
  @Test("ZoomableImageViewController updates image and preserves zoom scale and content offset")
  @MainActor
  func testZoomableImageViewControllerUpdateImage() async throws {
    let thumb = UIImage(systemName: "photo") ?? UIImage()
    let full = UIImage(systemName: "photo.fill") ?? UIImage()

    let vc = ZoomableImageViewController(uiImage: thumb, altText: "Test Alt", liveTextSupported: false)
    _ = vc.view
    vc.view.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
    vc.view.layoutIfNeeded()

    let scrollView = vc.view.subviews.compactMap { $0 as? UIScrollView }.first
    #expect(scrollView != nil)
    scrollView?.zoomScale = 2.5
    scrollView?.contentOffset = CGPoint(x: 15, y: 25)

    let imageView = scrollView?.subviews.compactMap { $0 as? UIImageView }.first
    #expect(imageView != nil)
    #expect(imageView?.image === thumb)

    // Update with full-resolution original image
    vc.updateImage(full)

    #expect(imageView?.image === full)
    #expect(scrollView?.zoomScale == 2.5)
    #expect(scrollView?.contentOffset == CGPoint(x: 15, y: 25))

    // Updating with identical image object is a no-op that preserves state
    vc.updateImage(full)
    #expect(imageView?.image === full)
    #expect(scrollView?.zoomScale == 2.5)
    #expect(scrollView?.contentOffset == CGPoint(x: 15, y: 25))
  }
#endif

  @Test("Memory thumbnail hits and revision checks succeed concurrently with disk writes")
  func testMemoryHitsAndRevisionsConcurrentWithDiskWrites() async {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("mls-cache-concurrent-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let cache = MLSImageCache(baseCacheDir: tempDir)
    let userDID = "did:plc:concurrent_\(UUID().uuidString)"
    let warmBlobID = "blob_warm_\(UUID().uuidString)"
    let thumbData = createTestImageData(width: 200, height: 200)

    let expectedRevision = await cache.revision(for: userDID)
    let warmThumb = await cache.getThumbnailCGImage(
      blobId: warmBlobID,
      userDID: userDID,
      maxPixelSize: 100,
      knownData: thumbData,
      expectedRevision: expectedRevision
    )
    #expect(warmThumb != nil)

    let writePayload = Data(repeating: 0x5A, count: 64 * 1024)

    await withTaskGroup(of: Void.self) { group in
      for index in 0..<12 {
        group.addTask {
          await cache.put(
            blobId: "blob_write_\(index)",
            userDID: userDID,
            imageData: writePayload,
            expectedRevision: expectedRevision
          )
        }
      }

      for _ in 0..<24 {
        group.addTask {
          let hit = await cache.getThumbnailCGImage(
            blobId: warmBlobID,
            userDID: userDID,
            maxPixelSize: 100,
            expectedRevision: expectedRevision
          )
          #expect(hit != nil)
          let rev = await cache.revision(for: userDID)
          #expect(rev == expectedRevision)
        }
      }
    }

    await cache.waitForBackgroundMaintenance()
  }

  @Test("Coalesced background eviction trims disk cache to maxSizeBytes budget")
  func testCoalescedBackgroundEvictionTrimsToBudget() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("mls-cache-evict-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let budget: Int64 = 20_000
    let cache = MLSImageCache(baseCacheDir: tempDir, maxSizeBytes: budget)
    let userDID = "did:plc:evict_\(UUID().uuidString)"
    let chunk = Data(repeating: 0xEE, count: 8_000)

    // Write 5 blobs (40,000 bytes total > 20,000 byte budget)
    for index in 0..<5 {
      let accepted = await cache.put(blobId: "blob_\(index)", userDID: userDID, imageData: chunk)
      #expect(accepted)
      // Brief yield so modification timestamps remain ordered for LRU eviction
      try await Task.sleep(for: .milliseconds(15))
    }

    await cache.waitForBackgroundMaintenance()

    // Measure actual remaining bytes on disk
    var totalDiskBytes: Int64 = 0
    if let enumerator = FileManager.default.enumerator(
      at: tempDir,
      includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) {
      for case let fileURL as URL in enumerator {
        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        if values.isDirectory == false, let size = values.fileSize {
          totalDiskBytes += Int64(size)
        }
      }
    }

    #expect(totalDiskBytes <= budget)
    // Most recently written blob should survive LRU eviction
    let newest = await cache.getOriginalData(blobId: "blob_4", userDID: userDID)
    #expect(newest == chunk)
    // Oldest blob should have been evicted
    let oldest = await cache.getOriginalData(blobId: "blob_0", userDID: userDID)
    #expect(oldest == nil)
  }

  @Test("MLSImageCache decodes full-resolution CGImage off @MainActor")
  @MainActor
  func testDecodeFullResolutionImageOffMainActor() async {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("mls-cache-decode-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let cache = MLSImageCache(baseCacheDir: tempDir)
    let imageData = createTestImageData(width: 320, height: 240)

    let cgImage = await cache.decodeFullResolutionImage(from: imageData)
    #expect(cgImage != nil)
    if let cgImage {
      #expect(cgImage.width >= 320)
      #expect(cgImage.height >= 240)
      let wrapped = PlatformImage.image(from: cgImage)
      #expect(wrapped != nil)
    }
  }

  @Test("BlobCrypto.decryptAsync decrypts off @MainActor and preserves errors")
  @MainActor
  func testBlobCryptoDecryptAsyncFromMainActor() async throws {
    let plaintext = createTestImageData(width: 120, height: 80)
    let encrypted = try BlobCrypto.encrypt(plaintext: plaintext)

    let decrypted = try await BlobCrypto.decryptAsync(
      ciphertext: encrypted.ciphertext,
      key: encrypted.key,
      iv: encrypted.iv,
      expectedSHA256: encrypted.sha256
    )
    #expect(decrypted == plaintext)

    await #expect(throws: BlobCryptoError.integrityCheckFailed) {
      _ = try await BlobCrypto.decryptAsync(
        ciphertext: encrypted.ciphertext,
        key: encrypted.key,
        iv: encrypted.iv,
        expectedSHA256: String(repeating: "0", count: 64)
      )
    }
  }
}
