import CryptoKit
import Foundation
import Testing
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
@testable import Catbird

@Suite("MLSImageCache Isolation Tests")
struct MLSImageCacheIsolationTests {

  @Test("Image cache is partitioned strictly per user DID")
  func testImageCachePartitioning() async throws {
    let cache = MLSImageCache.shared
    let userA = "did:plc:alice_\(UUID().uuidString)"
    let userB = "did:plc:bob_\(UUID().uuidString)"
    let blobID = "blob_shared_\(UUID().uuidString)"

    defer {
      Task {
        await cache.purge(for: userA)
        await cache.purge(for: userB)
      }
    }

    // Create distinct test image bytes
    #if os(iOS)
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20))
    let imageA = renderer.image { ctx in
      UIColor.red.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
    }
    let imageB = renderer.image { ctx in
      UIColor.blue.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
    }
    let dataA = imageA.pngData()!
    let dataB = imageB.pngData()!
    #else
    let repA = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: 20,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .calibratedRGB,
      bytesPerRow: 0, bitsPerPixel: 0
    )!
    let dataA = repA.representation(using: .png, properties: [:])!
    let repB = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: 20,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .calibratedRGB,
      bytesPerRow: 0, bitsPerPixel: 0
    )!
    let dataB = repB.representation(using: .png, properties: [:])!
    #endif

    // User A puts image for blobID
    await cache.put(blobId: blobID, userDID: userA, imageData: dataA)

    // User A must hit cache
    let cachedA = await cache.get(blobId: blobID, userDID: userA)
    #expect(cachedA != nil)

    // User B must get nil (cross-account cache miss)
    let cachedB = await cache.get(blobId: blobID, userDID: userB)
    #expect(cachedB == nil)

    // User B puts own image for the same blobID
    await cache.put(blobId: blobID, userDID: userB, imageData: dataB)
    let newCachedB = await cache.get(blobId: blobID, userDID: userB)
    #expect(newCachedB != nil)
  }

  @Test("Purge for user DID removes only that user's cached attachments")
  func testImageCachePurge() async throws {
    let cache = MLSImageCache.shared
    let userA = "did:plc:alice_\(UUID().uuidString)"
    let userB = "did:plc:bob_\(UUID().uuidString)"
    let blobID = "blob_purge_\(UUID().uuidString)"

    defer {
      Task {
        await cache.purge(for: userA)
        await cache.purge(for: userB)
      }
    }

    #if os(iOS)
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10))
    let image = renderer.image { ctx in
      UIColor.green.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
    }
    let data = image.pngData()!
    #else
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 10, pixelsHigh: 10,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .calibratedRGB,
      bytesPerRow: 0, bitsPerPixel: 0
    )!
    let data = rep.representation(using: .png, properties: [:])!
    #endif

    await cache.put(blobId: blobID, userDID: userA, imageData: data)
    await cache.put(blobId: blobID, userDID: userB, imageData: data)

    // Purge only user A
    await cache.purge(for: userA)

    #expect(await cache.get(blobId: blobID, userDID: userA) == nil)
    #expect(await cache.get(blobId: blobID, userDID: userB) != nil)
  }

  @Test("Moving an encrypted cache file across account directories fails authentication and deletes the file")
  func testTransplantedFileAcrossAccountsFailsAuthentication() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("MLSImageCacheIsolation-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let keychain = InMemoryImageCacheKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    let userA = "did:plc:transplantalice0000001"
    let userB = "did:plc:transplantbob000000002"
    let blobID = "blob-cross-account"
    let dataA = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0x11, count: 64)
    let dataB = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0x22, count: 64)

    #expect(await cache.put(blobId: blobID, userDID: userA, imageData: dataA))
    #expect(await cache.put(blobId: "other-blob", userDID: userB, imageData: dataB))

    let hashedName = SHA256.hash(data: Data(blobID.utf8)).map { String(format: "%02x", $0) }.joined()
    let fileA = tempDir
      .appendingPathComponent("did_plc_transplantalice0000001", isDirectory: true)
      .appendingPathComponent(hashedName)
    let transplantedFileB = tempDir
      .appendingPathComponent("did_plc_transplantbob000000002", isDirectory: true)
      .appendingPathComponent(hashedName)

    let ciphertextA = try Data(contentsOf: fileA)
    try ciphertextA.write(to: transplantedFileB, options: [.atomic])

    // Reading transplanted ciphertext under user B must fail authentication, delete the file, and return nil
    #expect(await cache.getOriginalData(blobId: blobID, userDID: userB) == nil)
    #expect(!FileManager.default.fileExists(atPath: transplantedFileB.path))

    // User A's own cached entry remains intact
    #expect(await cache.getOriginalData(blobId: blobID, userDID: userA) == dataA)
  }

  @Test("Purging one account deletes only that account's Keychain key")
  func testPurgeDestroysOnlyTargetAccountKey() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("MLSImageCacheKeyIsolation-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let keychain = InMemoryImageCacheKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    let userA = "did:plc:keyisoalice00000000001"
    let userB = "did:plc:keyisobob0000000000002"
    let blobID = "blob-key-iso"
    let payload = Data(repeating: 0x42, count: 128)

    #expect(await cache.put(blobId: blobID, userDID: userA, imageData: payload))
    #expect(await cache.put(blobId: blobID, userDID: userB, imageData: payload))

    await cache.purge(for: userA)

    #expect(keychain.entry(forAccount: MLSImageCache.keyAccountIdentifier(for: userA)) == nil)
    #expect(keychain.entry(forAccount: MLSImageCache.keyAccountIdentifier(for: userB)) != nil)
    #expect(await cache.getOriginalData(blobId: blobID, userDID: userA) == nil)
    #expect(await cache.getOriginalData(blobId: blobID, userDID: userB) == payload)
  }
}
