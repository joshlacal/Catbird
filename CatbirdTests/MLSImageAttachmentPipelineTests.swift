//
//  MLSImageAttachmentPipelineTests.swift
//  CatbirdTests
//
//  End-to-end regression tests for encrypted MLS image attachments:
//  - Space-credentialed `relaySpaceCredential` + RFC 9421 PoP + `relaySpaceRead` (`com.atproto.space.getBlob`)
//  - Content-addressed CID verification & AES-256-GCM decrypt roundtrip
//  - Credential caching & single 401 eviction+retry
//  - Personal mailbox Space routing
//  - `MLSImageCache` disk persistence for Space locators containing `/` and `|`
//  - `MLSImageSender.prepareImageForUpload` normalization, EXIF stripping, orientation baking, and size capping
//

import CatbirdMLSCore
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Petrel
import Testing
import UniformTypeIdentifiers

@testable import Catbird

@Suite("MLS Encrypted Image Attachment Pipeline")
struct MLSImageAttachmentPipelineTests {
  // MARK: - Helpers

  private static func makeTestImageData(
    width: Int,
    height: Int,
    type: UTType,
    orientation: UInt32? = nil,
    includeGPSMetadata: Bool = false
  ) throws -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: colorSpace,
      bitmapInfo: bitmapInfo
    ) else {
      throw NSError(domain: "MLSImageAttachmentPipelineTests", code: 1)
    }
    // Paint non-uniform RGB gradient so lossy compression produces realistic non-trivial byte sizes.
    for y in 0..<height {
      for x in 0..<width {
        let r = CGFloat((x * 7 + y * 3) % 256) / 255.0
        let g = CGFloat((x * 11 + y * 5) % 256) / 255.0
        let b = CGFloat((x * 13 + y * 17) % 256) / 255.0
        context.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
        context.fill(CGRect(x: x, y: y, width: 1, height: 1))
      }
    }
    guard let cgImage = context.makeImage() else {
      throw NSError(domain: "MLSImageAttachmentPipelineTests", code: 2)
    }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      output as CFMutableData,
      type.identifier as CFString,
      1,
      nil
    ) else {
      throw NSError(domain: "MLSImageAttachmentPipelineTests", code: 3)
    }
    var properties: [CFString: Any] = [:]
    if let orientation {
      properties[kCGImagePropertyOrientation] = orientation
    }
    if includeGPSMetadata {
      properties[kCGImagePropertyGPSDictionary] = [
        kCGImagePropertyGPSLatitude: 37.7749,
        kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLongitude: 122.4194,
        kCGImagePropertyGPSLongitudeRef: "W"
      ]
    }
    CGImageDestinationAddImage(destination, cgImage, properties.isEmpty ? nil : properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      throw NSError(domain: "MLSImageAttachmentPipelineTests", code: 4)
    }
    return output as Data
  }

  private static func parseSignatureBytes(from signatureHeader: String) -> Data? {
    let prefix = "atproto-space-credential=:"
    guard signatureHeader.hasPrefix(prefix), signatureHeader.hasSuffix(":") else {
      return nil
    }
    let start = signatureHeader.index(signatureHeader.startIndex, offsetBy: prefix.count)
    let end = signatureHeader.index(before: signatureHeader.endIndex)
    return Data(base64Encoded: String(signatureHeader[start..<end]))
  }

  private static func verifyWirePoPSignature(
    credentialJWT: String,
    audience: String,
    signatureInput: String,
    signatureHeader: String,
    cnfDidKey: String
  ) throws -> Bool {
    let expectedParams = #"("authorization" "atproto-space-audience");tag="atproto-space-credential""#
    guard signatureInput == "atproto-space-credential=\(expectedParams)",
          let sigBytes = parseSignatureBytes(from: signatureHeader)
    else {
      return false
    }
    let didKey = try P256DIDKey(cnfDidKey)
    let publicKey = try didKey.publicKey
    let authorization = "Atproto-Space-Credential \(credentialJWT)"
    let base =
      #""authorization": "# + authorization + "\n"
      + #""atproto-space-audience": "# + audience + "\n"
      + #""@signature-params": "# + expectedParams
    let ecdsaSig = try P256.Signing.ECDSASignature(rawRepresentation: sigBytes)
    return publicKey.isValidSignature(ecdsaSig, for: Data(base.utf8))
  }

  private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    var delegationCalls = 0
    var serviceAuthCalls: [(aud: String, lxm: String)] = []
    var credentialRelayCalls = 0
    var readRelayCalls = 0
    var mailboxCalls = 0
    var lastCnfKey: String?
    var lastReadBody: [String: Any]?
    var lastReadAuthHeader: String?

    func record(_ block: (Recorder) -> Void) {
      lock.withLock { block(self) }
    }
  }

  // MARK: - Relayed Conversation Space Blob Fetch Tests

  @Test("Cross-PDS conversation Space blob fetch signs RFC 9421 PoP, verifies CID, and decrypts")
  func conversationSpaceBlobFetchAndDecryptRoundtrip() async throws {
    let plaintext = try Self.makeTestImageData(width: 24, height: 16, type: .jpeg)
    let encrypted = try BlobCrypto.encrypt(plaintext: plaintext)
    let expectedCID = CID.fromBlob(encrypted.ciphertext)

    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.labyrinth.conversation/convo123-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let viewerDID = "did:plc:6x2t6llidn5hj56zhrtd7qnv"
    let deviceId = "550e8400-e29b-41d4-a716-446655440000"
    let locator = MLSSpaceBlobLocator.makeLocator(
      spaceURI: spaceURI,
      repoDID: writerDID,
      cid: expectedCID.string
    )

    let recorder = Recorder()
    let issuedCredentialJWT = "eyJhbGciOiJFUzI1NiJ9.eyJleHAiOjQxMDI0NDQ4MDB9.sig-v1"

    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { viewerDID },
      getDelegationToken: { space in
        #expect(space.uriString() == spaceURI)
        recorder.record { $0.delegationCalls += 1 }
        return "delegation-tok-1"
      },
      mintServiceAuth: { aud, lxm in
        recorder.record { $0.serviceAuthCalls.append((aud, lxm)) }
        return "svc-jwt-\(lxm)"
      },
      performRelayRequest: { request, _ in
        let path = request.url?.path ?? ""
        let body = request.httpBody ?? Data()
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])

        if path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer svc-jwt-blue.catbird.chat.relaySpaceCredential")
          #expect(json["actorDeviceId"] as? String == deviceId)
          #expect(json["authorityDid"] as? String == "did:web:chat.catbird.blue")
          #expect(json["space"] as? String == spaceURI)
          #expect(json["delegationToken"] as? String == "delegation-tok-1")
          let cnfKey = try #require(json["cnfKey"] as? String)
          #expect(cnfKey.hasPrefix("did:key:z"))
          recorder.record {
            $0.credentialRelayCalls += 1
            $0.lastCnfKey = cnfKey
          }
          let respJSON = #"{"credential":"\#(issuedCredentialJWT)","expiresAt":"2099-12-31T23:59:59Z"}"#
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(respJSON.utf8))
        }

        if path == "/xrpc/blue.catbird.chat.relaySpaceRead" {
          let authHeader = request.value(forHTTPHeaderField: "Authorization")
          let cnfKey = try #require(recorder.lastCnfKey)
          let sigInput = try #require(json["signatureInput"] as? String)
          let sig = try #require(json["signature"] as? String)
          let audience = try #require(json["spaceAudience"] as? String)
          let credential = try #require(json["credential"] as? String)

          #expect(authHeader == "Bearer svc-jwt-blue.catbird.chat.relaySpaceRead")
          #expect(json["actorDeviceId"] as? String == deviceId)
          #expect(json["targetDid"] as? String == writerDID)
          #expect(json["nsid"] as? String == "com.atproto.space.getBlob")
          #expect(audience == writerDID)
          #expect(credential == issuedCredentialJWT)
          #expect(json["query"] as? String == MLSSpaceBlobFetcher.encodeGetBlobQuery(
            cid: expectedCID.string,
            repo: writerDID,
            space: spaceURI
          ))

          let validPoP = try Self.verifyWirePoPSignature(
            credentialJWT: credential,
            audience: audience,
            signatureInput: sigInput,
            signatureHeader: sig,
            cnfDidKey: cnfKey
          )
          #expect(validPoP)

          recorder.record {
            $0.readRelayCalls += 1
            $0.lastReadBody = json
            $0.lastReadAuthHeader = authHeader
          }
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: encrypted.ciphertext)
        }

        Issue.record("Unexpected relay path: \(path)")
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 500, data: Data())
      },
      fetchPersonalMailboxBlob: { _, _, _ in
        recorder.record { $0.mailboxCalls += 1 }
        Issue.record("Conversation Space blob must not route to personal mailbox reader")
        return (500, nil)
      }
    )

    let fetcher = MLSSpaceBlobFetcher()
    let (status, fetchedCiphertext) = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: deviceId,
      environment: .production,
      transport: transport
    )
    #expect(status == 200)
    let ciphertext = try #require(fetchedCiphertext)
    #expect(ciphertext == encrypted.ciphertext)

    let decrypted = try BlobCrypto.decrypt(
      ciphertext: ciphertext,
      key: encrypted.key,
      iv: encrypted.iv,
      expectedSHA256: encrypted.sha256
    )
    #expect(decrypted == plaintext)
    #expect(recorder.delegationCalls == 1)
    #expect(recorder.credentialRelayCalls == 1)
    #expect(recorder.readRelayCalls == 1)
    #expect(recorder.mailboxCalls == 0)

    // Second fetch in the same conversation Space should reuse the cached Space credential.
    let (secondStatus, secondCiphertext) = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: deviceId,
      environment: .production,
      transport: transport
    )
    #expect(secondStatus == 200)
    #expect(secondCiphertext == encrypted.ciphertext)
    #expect(recorder.delegationCalls == 1)
    #expect(recorder.credentialRelayCalls == 1)
    #expect(recorder.readRelayCalls == 2)
  }

  @Test("Cached Space credential rejected with HTTP 401 is evicted and retried once")
  func cachedCredentialRefreshesOnceOn401() async throws {
    let payload = Data("encrypted-blob-payload".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.labyrinth.conversation/retry-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)

    let recorder = Recorder()
    let fetcher = MLSSpaceBlobFetcher()
    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in
        recorder.record { $0.delegationCalls += 1 }
        return "dt-\(recorder.delegationCalls)"
      },
      mintServiceAuth: { _, lxm in "sa-\(lxm)" },
      performRelayRequest: { request, _ in
        let path = request.url?.path ?? ""
        if path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          recorder.record { $0.credentialRelayCalls += 1 }
          let jwt = "hdr.eyJleHAiOjQxMDI0NDQ4MDB9.sig-\(recorder.credentialRelayCalls)"
          let body = #"{"credential":"\#(jwt)","expiresAt":"2099-12-31T23:59:59Z"}"#
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(body.utf8))
        }
        recorder.record { $0.readRelayCalls += 1 }
        // Call 1 succeeds (populates cache). Call 2 returns 401 (stale cached cred). Call 3 succeeds with refreshed cred.
        if recorder.readRelayCalls == 2 {
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 401, data: Data("expired".utf8))
        }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    // First call primes the cache.
    let first = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
      environment: .production,
      transport: transport
    )
    #expect(first.responseCode == 200)
    #expect(recorder.credentialRelayCalls == 1)

    // Second call uses cached credential -> gets 401 -> evicts -> exchanges fresh credential -> retries -> 200.
    let second = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
      environment: .production,
      transport: transport
    )
    #expect(second.responseCode == 200)
    #expect(second.data == payload)
    #expect(recorder.credentialRelayCalls == 2)
    #expect(recorder.readRelayCalls == 3)
  }

  @Test("Corrupted blob failing CID verification is rejected fail-closed")
  func corruptedBlobFailsCIDVerification() async throws {
    let original = Data("valid-ciphertext-bytes".utf8)
    let tampered = Data("tampered-ciphertext-bytes".utf8)
    let expectedCID = CID.fromBlob(original)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.labyrinth.conversation/cidcheck-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: expectedCID.string)

    let fetcher = MLSSpaceBlobFetcher()
    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in "dt" },
      mintServiceAuth: { _, _ in "sa" },
      performRelayRequest: { request, _ in
        if request.url?.path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          return MLSSpaceBlobRelayTransport.HTTPResponse(
            statusCode: 200,
            data: Data(#"{"credential":"a.b.c","expiresAt":"2099-12-31T23:59:59Z"}"#.utf8)
          )
        }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: tampered)
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    await #expect(throws: MLSSpaceBlobLocatorError.cidMismatch(
      expected: expectedCID.string,
      actual: CID.fromBlob(tampered).string
    )) {
      _ = try await fetcher.fetchEncryptedBlob(
        blobId: locator,
        actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
        environment: .production,
        transport: transport
      )
    }
  }

  @Test("Relayed 404 propagates cleanly without spurious credential retry")
  func relayed404PropagatesWithoutRetry() async throws {
    let payload = Data("missing-blob".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.labyrinth.conversation/missing-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)

    let recorder = Recorder()
    let fetcher = MLSSpaceBlobFetcher()
    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in "dt" },
      mintServiceAuth: { _, _ in "sa" },
      performRelayRequest: { request, _ in
        if request.url?.path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          recorder.record { $0.credentialRelayCalls += 1 }
          return MLSSpaceBlobRelayTransport.HTTPResponse(
            statusCode: 200,
            data: Data(#"{"credential":"a.b.c","expiresAt":"2099-12-31T23:59:59Z"}"#.utf8)
          )
        }
        recorder.record { $0.readRelayCalls += 1 }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 404, data: Data("not found".utf8))
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    let result = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
      environment: .production,
      transport: transport
    )
    #expect(result.responseCode == 404)
    #expect(result.data == nil)
    #expect(recorder.credentialRelayCalls == 1)
    #expect(recorder.readRelayCalls == 1)
  }

  @Test("Personal mailbox Space locator reads via own-PDS mailbox transport and verifies CID")
  func personalMailboxSpaceRoutesDirectly() async throws {
    let payload = Data("mailbox-encrypted-blob".utf8)
    let cid = CID.fromBlob(payload)
    let ownerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let spaceURI = "at:space/\(ownerDID)/blue.catbird.labyrinth.mailbox/self"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: ownerDID, cid: cid.string)

    let recorder = Recorder()
    let fetcher = MLSSpaceBlobFetcher()
    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { ownerDID },
      getDelegationToken: { _ in
        Issue.record("Mailbox Space must not call getDelegationToken")
        return ""
      },
      mintServiceAuth: { _, _ in
        Issue.record("Mailbox Space must not mint relay service auth")
        return ""
      },
      performRelayRequest: { _, _ in
        Issue.record("Mailbox Space must not call relaySpaceRead")
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 500, data: Data())
      },
      fetchPersonalMailboxBlob: { space, repo, requestedCID in
        #expect(space.uriString() == spaceURI)
        #expect(repo.description == ownerDID)
        #expect(requestedCID == cid)
        recorder.record { $0.mailboxCalls += 1 }
        return (200, payload)
      }
    )

    let result = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: nil,
      environment: .production,
      transport: transport
    )
    #expect(result.responseCode == 200)
    #expect(result.data == payload)
    #expect(recorder.mailboxCalls == 1)
  }

  // MARK: - MLSImageCache Disk Persistence Tests

  @Test("MLSImageCache persists, retrieves, and removes Space blob locators containing slashes and pipes")
  func imageCacheHandlesSpaceLocators() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("mls-image-cache-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let cache = MLSImageCache(baseCacheDir: tempDir)
    let userDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let spaceLocator = "at:space/did:web:chat.catbird.blue/blue.catbird.labyrinth.conversation/019abc-0|did:plc:6x2t6llidn5hj56zhrtd7qnv|bafkreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku"
    let imageData = try Self.makeTestImageData(width: 32, height: 24, type: .png)

    await cache.put(blobId: spaceLocator, userDID: userDID, imageData: imageData)

    let roundtrippedData = await cache.getOriginalData(blobId: spaceLocator, userDID: userDID)
    #expect(roundtrippedData == imageData)

    let thumbnail = await cache.getThumbnail(blobId: spaceLocator, userDID: userDID, maxPixelSize: 64)
    #expect(thumbnail != nil)

    await cache.remove(blobIds: [spaceLocator], userDID: userDID)
    let afterRemove = await cache.getOriginalData(blobId: spaceLocator, userDID: userDID)
    #expect(afterRemove == nil)
  }

  // MARK: - MLSImageSender Preparation Tests

  @Test("Image preparation strips GPS metadata, bakes EXIF orientation, and transcodes HEIC to JPEG")
  func prepareImageStripsMetadataBakesOrientationAndNormalizesHEIC() throws {
    // 40x20 raw pixels with EXIF orientation 6 (90° CW) must bake into 20x40 upright dimensions.
    let orientedJPEG = try Self.makeTestImageData(
      width: 40,
      height: 20,
      type: .jpeg,
      orientation: 6,
      includeGPSMetadata: true
    )
    let prepared = try MLSImageSender.prepareImageForUpload(from: orientedJPEG)
    #expect(prepared.contentType == "image/jpeg")
    #expect(prepared.width == 20)
    #expect(prepared.height == 40)
    #expect(prepared.data.count <= MLSImageSender.maxPlaintextBytes)

    // Verify GPS metadata was stripped from the output JPEG.
    let outSource = try #require(CGImageSourceCreateWithData(prepared.data as CFData, nil))
    let outProps = CGImageSourceCopyPropertiesAtIndex(outSource, 0, nil) as? [CFString: Any]
    #expect(outProps?[kCGImagePropertyGPSDictionary] == nil)

    // If the runtime supports HEIC encoding, verify HEIC is transcoded to universal JPEG.
    if let heicData = try? Self.makeTestImageData(width: 24, height: 18, type: .heic, includeGPSMetadata: true) {
      #expect(MLSImageSender.detectMimeType(from: heicData) == "image/heic")
      let preparedHEIC = try MLSImageSender.prepareImageForUpload(from: heicData)
      #expect(preparedHEIC.contentType == "image/jpeg")
      #expect(preparedHEIC.width == 24)
      #expect(preparedHEIC.height == 18)
      let heicOutSource = try #require(CGImageSourceCreateWithData(preparedHEIC.data as CFData, nil))
      let heicOutProps = CGImageSourceCopyPropertiesAtIndex(heicOutSource, 0, nil) as? [CFString: Any]
      #expect(heicOutProps?[kCGImagePropertyGPSDictionary] == nil)
    }
  }

  @Test("Image preparation enforces plaintext budget strictly below 10 MiB so ciphertext fits 10 MiB limit")
  func prepareImageEnforcesMaxBytesAndRejectsInvalidData() throws {
    #expect(MLSImageSender.maxPlaintextBytes + 16 < 10 * 1024 * 1024)

    let largePNG = try Self.makeTestImageData(width: 256, height: 256, type: .png)
    #expect(largePNG.count > 12_000)

    let constrained = try MLSImageSender.prepareImageForUpload(from: largePNG, maxBytes: 12_000)
    #expect(constrained.contentType == "image/png")
    #expect(constrained.data.count <= 12_000)
    #expect(constrained.width > 0 && constrained.height > 0)

    #expect(throws: MLSImagePreparationError.invalidImageFormat) {
      _ = try MLSImageSender.prepareImageForUpload(from: Data("not-an-image".utf8))
    }
    #expect(throws: MLSImagePreparationError.invalidImageFormat) {
      _ = try MLSImageSender.prepareImageForUpload(from: Data())
    }
  }
}
