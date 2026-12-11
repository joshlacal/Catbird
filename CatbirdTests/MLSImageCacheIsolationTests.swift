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

  private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("MLSImageCacheIsolationTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func hashedFileName(for blobId: String) -> String {
    let digest = SHA256.hash(data: Data(blobId.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  private func sanitizedDID(_ userDID: String) -> String {
    userDID
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: ":", with: "_")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "#", with: "_")
      .replacingOccurrences(of: "?", with: "_")
  }

  @Test("Image cache is partitioned strictly per user DID with distinct encryption keys")
  func testImageCachePartitioning() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userA = "did:plc:alice_\(UUID().uuidString)"
    let userB = "did:plc:bob_\(UUID().uuidString)"
    let blobID = "blob_shared_\(UUID().uuidString)"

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

    // Distinct 256-bit keys must exist per account
    let keyA = try #require(keychain.storedItem(account: MLSImageCache.keyAccount(for: userA)))
    let keyB = try #require(keychain.storedItem(account: MLSImageCache.keyAccount(for: userB)))
    #expect(keyA.data.count == 32)
    #expect(keyB.data.count == 32)
    #expect(keyA.data != keyB.data)
  }

  @Test("Purge for user DID removes only that user's cached attachments and Keychain key")
  func testImageCachePurge() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userA = "did:plc:alice_\(UUID().uuidString)"
    let userB = "did:plc:bob_\(UUID().uuidString)"
    let blobID = "blob_purge_\(UUID().uuidString)"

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
    #expect(keychain.storedItem(account: MLSImageCache.keyAccount(for: userA)) == nil)
    #expect(keychain.storedItem(account: MLSImageCache.keyAccount(for: userB)) != nil)
  }

  @Test("Moving an encrypted file across account directories fails authentication and deletes it")
  func testCrossAccountFileMoveFailsAuthenticationAndDeletesFile() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userA = "did:plc:alice_move_\(UUID().uuidString)"
    let userB = "did:plc:bob_move_\(UUID().uuidString)"
    let blobID = "blob_moved_\(UUID().uuidString)"

    let dataA = Data("alice-secret-image-bytes".utf8)
    let dataB = Data("bob-other-image-bytes".utf8)

    await cache.put(blobId: blobID, userDID: userA, imageData: dataA)
    // Prime user B's directory and Keychain key with an unrelated blob
    await cache.put(blobId: "blob_bob_other", userDID: userB, imageData: dataB)

    let fileA = tempDir
      .appendingPathComponent(sanitizedDID(userA), isDirectory: true)
      .appendingPathComponent(hashedFileName(for: blobID))
    let movedToB = tempDir
      .appendingPathComponent(sanitizedDID(userB), isDirectory: true)
      .appendingPathComponent(hashedFileName(for: blobID))
    try FileManager.default.copyItem(at: fileA, to: movedToB)

    // Reading as user B must fail authentication, delete the moved file, and return nil
    #expect(await cache.getOriginalData(blobId: blobID, userDID: userB) == nil)
    #expect(!FileManager.default.fileExists(atPath: movedToB.path))

    // User A's original file must remain intact and readable
    #expect(await cache.getOriginalData(blobId: blobID, userDID: userA) == dataA)
  }
}
