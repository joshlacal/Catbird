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

    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.partridge.conversation/convo123-0"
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
    #expect((recorder.delegationCalls, recorder.credentialRelayCalls) == (1, 1))
    #expect(recorder.readRelayCalls == 2)
    #expect(Set(recorder.serviceAuthCalls.map(\.aud)) == ["did:web:chat.catbird.blue#atproto_mls"])
  }

  @Test("Cached Space credential rejected with HTTP 401 is evicted and retried once")
  func cachedCredentialRefreshesOnceOn401() async throws {
    let payload = Data("encrypted-blob-payload".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.partridge.conversation/retry-0"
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
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.partridge.conversation/cidcheck-0"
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
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.partridge.conversation/missing-0"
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
    let spaceURI = "at:space/\(ownerDID)/blue.catbird.partridge.mailbox/self"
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

  // MARK: - Concurrency, Coalescing, Pipelining & Invalidation Tests

  private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
      await withCheckedContinuation { continuation in
        let shouldResumeImmediately: Bool = lock.withLock {
          if isOpen {
            return true
          }
          waiters.append(continuation)
          return false
        }
        if shouldResumeImmediately {
          continuation.resume()
        }
      }
    }

    func open() {
      let pending: [CheckedContinuation<Void, Never>] = lock.withLock {
        guard !isOpen else { return [] }
        isOpen = true
        let current = waiters
        waiters.removeAll()
        return current
      }
      for continuation in pending {
        continuation.resume()
      }
    }
  }

  private final class AsyncBarrier: @unchecked Sendable {
    private let lock = NSLock()
    private let parties: Int
    private var arrivals = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(parties: Int) {
      self.parties = parties
    }

    var arrivalCount: Int {
      lock.withLock { arrivals }
    }

    func arriveAndWait() async {
      await withCheckedContinuation { continuation in
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
          arrivals += 1
          if arrivals >= parties {
            let current = waiters
            waiters.removeAll()
            return current + [continuation]
          }
          waiters.append(continuation)
          return []
        }
        for waiter in toResume {
          waiter.resume()
        }
      }
    }
  }

  private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
      self.current = initial
    }

    func now() -> Date {
      lock.withLock { current }
    }

    func advance(by interval: TimeInterval) {
      lock.withLock {
        current = current.addingTimeInterval(interval)
      }
    }
  }

  private final class ConcurrencyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    var delegationCalls = 0
    var credentialAuthMints = 0
    var readAuthMints = 0
    var credentialRelayCalls = 0
    var readRelayCalls = 0
    var readAuthHeaders: [String] = []
    var readCredentials: [String] = []
    var exchangeObservedCancellation = false

    func record<T>(_ block: (ConcurrencyRecorder) -> T) -> T {
      lock.withLock { block(self) }
    }
  }

  @Test("Concurrent cold-cache stampede coalesces into one credential exchange and distinct single-use read tokens")
  func concurrentColdCacheStampedeCoalescesCredentialAndUsesUniqueReadTokens() async throws {
    let payload = Data("stampede-encrypted-blob".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.partridge.conversation/stampede-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)
    let callerCount = 8

    let recorder = ConcurrencyRecorder()
    // 8 callers' relaySpaceRead mints + 1 shared relaySpaceCredential call must all overlap.
    let readAuthBarrier = AsyncBarrier(parties: callerCount + 1)
    let fetcher = MLSSpaceBlobFetcher()

    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in
        recorder.record { $0.delegationCalls += 1 }
        return "dt-stampede"
      },
      mintServiceAuth: { _, lxm in
        if lxm == MLSSpaceBlobFetcher.relaySpaceCredentialNSID {
          let n = recorder.record { state -> Int in
            state.credentialAuthMints += 1
            return state.credentialAuthMints
          }
          return "cred-sa-\(n)"
        }
        let n = recorder.record { state -> Int in
          state.readAuthMints += 1
          return state.readAuthMints
        }
        // Hold until all 8 callers have entered the cold-cache path concurrently.
        await readAuthBarrier.arriveAndWait()
        return "read-sa-\(n)"
      },
      performRelayRequest: { request, _ in
        let path = request.url?.path ?? ""
        if path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          // Ensure all 8 callers have joined the in-flight credential task before completing.
          await readAuthBarrier.arriveAndWait()
          let n = recorder.record { state -> Int in
            state.credentialRelayCalls += 1
            return state.credentialRelayCalls
          }
          let body = #"{"credential":"hdr.eyJleHAiOjQxMDI0NDQ4MDB9.stampede-\#(n)","expiresAt":"2099-12-31T23:59:59Z"}"#
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(body.utf8))
        }
        let authHeader = request.value(forHTTPHeaderField: "Authorization") ?? ""
        recorder.record {
          $0.readRelayCalls += 1
          $0.readAuthHeaders.append(authHeader)
        }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    try await withThrowingTaskGroup(of: (Int, Data?).self) { group in
      for _ in 0..<callerCount {
        group.addTask {
          try await fetcher.fetchEncryptedBlob(
            blobId: locator,
            actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
            environment: .production,
            transport: transport
          )
        }
      }
      var completed = 0
      for try await (code, data) in group {
        #expect(code == 200)
        #expect(data == payload)
        completed += 1
      }
      #expect(completed == callerCount)
    }

    #expect(recorder.record { $0.delegationCalls } == 1)
    #expect(recorder.record { $0.credentialAuthMints } == 1)
    #expect(recorder.record { $0.credentialRelayCalls } == 1)
    #expect(recorder.record { $0.readAuthMints } == callerCount)
    #expect(recorder.record { $0.readRelayCalls } == callerCount)

    let headers = recorder.record { $0.readAuthHeaders }
    #expect(headers.count == callerCount)
    #expect(Set(headers).count == callerCount)
  }

  @Test("Concurrent HTTP 401 retries coalesce into one credential refresh without replaying read tokens")
  func concurrent401RetriesCoalesceSingleRefresh() async throws {
    let payload = Data("concurrent-401-blob".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.partridge.conversation/retry-coalesce-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)
    let concurrentCallers = 4

    let recorder = ConcurrencyRecorder()
    let allRejectedBarrier = AsyncBarrier(parties: concurrentCallers)
    let refreshGate = AsyncGate()
    let fetcher = MLSSpaceBlobFetcher()

    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in
        let n = recorder.record { state -> Int in
          state.delegationCalls += 1
          return state.delegationCalls
        }
        return "dt-\(n)"
      },
      mintServiceAuth: { _, lxm in
        if lxm == MLSSpaceBlobFetcher.relaySpaceCredentialNSID {
          let n = recorder.record { state -> Int in
            state.credentialAuthMints += 1
            return state.credentialAuthMints
          }
          return "cred-sa-\(n)"
        }
        let n = recorder.record { state -> Int in
          state.readAuthMints += 1
          return state.readAuthMints
        }
        return "read-sa-\(n)"
      },
      performRelayRequest: { request, _ in
        let path = request.url?.path ?? ""
        if path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          let n = recorder.record { state -> Int in
            state.credentialRelayCalls += 1
            return state.credentialRelayCalls
          }
          if n == 2 {
            // Wait until all 4 callers have received 401 so they coalesce on this refresh.
            await refreshGate.wait()
          }
          let body = #"{"credential":"hdr.eyJleHAiOjQxMDI0NDQ4MDB9.v\#(n)","expiresAt":"2099-12-31T23:59:59Z"}"#
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(body.utf8))
        }

        let authHeader = request.value(forHTTPHeaderField: "Authorization") ?? ""
        let body = request.httpBody ?? Data()
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let cred = try #require(json["credential"] as? String)
        let callIndex = recorder.record { state -> Int in
          state.readRelayCalls += 1
          state.readAuthHeaders.append(authHeader)
          state.readCredentials.append(cred)
          return state.readRelayCalls
        }
        // Call 1 primes cache with v1. Subsequent reads presenting v1 receive 401.
        if callIndex > 1 && cred.hasSuffix(".v1") {
          await allRejectedBarrier.arriveAndWait()
          refreshGate.open()
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 401, data: Data("rotated".utf8))
        }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    // Prime the credential cache with v1.
    let primed = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
      environment: .production,
      transport: transport
    )
    #expect(primed.responseCode == 200)
    #expect(recorder.record { $0.credentialRelayCalls } == 1)

    // Trigger 4 concurrent fetches that all observe 401 for v1 and coalesce into 1 refresh to v2.
    try await withThrowingTaskGroup(of: (Int, Data?).self) { group in
      for _ in 0..<concurrentCallers {
        group.addTask {
          try await fetcher.fetchEncryptedBlob(
            blobId: locator,
            actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
            environment: .production,
            transport: transport
          )
        }
      }
      for try await (code, data) in group {
        #expect(code == 200)
        #expect(data == payload)
      }
    }

    #expect(recorder.record { $0.delegationCalls } == 2)
    #expect(recorder.record { $0.credentialRelayCalls } == 2)
    let headers = recorder.record { $0.readAuthHeaders }
    #expect(headers.count == 1 + concurrentCallers * 2)
    #expect(Set(headers).count == headers.count)
  }

  @Test("Cold-cache fetch overlaps getDelegationToken, credential service-auth, and single-use read service-auth")
  func coldCacheOverlapsIndependentPDSCallsConcurrently() async throws {
    let payload = Data("parallel-pds-blob".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.partridge.conversation/parallel-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)

    // All three independent PDS calls must enter concurrently for this 3-party barrier to release.
    let pdsBarrier = AsyncBarrier(parties: 3)
    let fetcher = MLSSpaceBlobFetcher()
    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in
        await pdsBarrier.arriveAndWait()
        return "dt-parallel"
      },
      mintServiceAuth: { _, lxm in
        await pdsBarrier.arriveAndWait()
        return "sa-\(lxm)"
      },
      performRelayRequest: { request, _ in
        if request.url?.path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          let body = #"{"credential":"hdr.eyJleHAiOjQxMDI0NDQ4MDB9.parallel","expiresAt":"2099-12-31T23:59:59Z"}"#
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(body.utf8))
        }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    let result = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
      environment: .production,
      transport: transport
    )
    #expect(result.responseCode == 200)
    #expect(result.data == payload)
    #expect(pdsBarrier.arrivalCount == 3)
  }

  @Test("Pre-warmed relaySpaceRead token is single-use and expires after 38 seconds")
  func prewarmedReadAuthIsSingleUseAndRespects38SecondLimit() async throws {
    let payload = Data("prewarm-blob".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.partridge.conversation/prewarm-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)

    let clock = MutableClock()
    let recorder = ConcurrencyRecorder()
    let fetcher = MLSSpaceBlobFetcher(nowProvider: { clock.now() })
    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in "dt-prewarm" },
      mintServiceAuth: { _, lxm in
        if lxm == MLSSpaceBlobFetcher.relaySpaceReadNSID {
          let n = recorder.record { state -> Int in
            state.readAuthMints += 1
            return state.readAuthMints
          }
          return "read-tok-\(n)"
        }
        return "cred-tok"
      },
      performRelayRequest: { request, _ in
        if request.url?.path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          let body = #"{"credential":"a.b.prewarm","expiresAt":"2099-12-31T23:59:59Z"}"#
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(body.utf8))
        }
        let authHeader = request.value(forHTTPHeaderField: "Authorization") ?? ""
        recorder.record {
          $0.readRelayCalls += 1
          $0.readAuthHeaders.append(authHeader)
        }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    // Pre-warm at t=0; repeated warm while fresh is a no-op.
    await fetcher.warmReadServiceAuth(environment: .production, transport: transport)
    await fetcher.warmReadServiceAuth(environment: .production, transport: transport)
    #expect(recorder.record { $0.readAuthMints } == 1)

    // First read at t=10s consumes the pre-warmed token without minting another.
    clock.advance(by: 10)
    let first = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
      environment: .production,
      transport: transport
    )
    #expect(first.responseCode == 200)
    #expect(recorder.record { $0.readAuthMints } == 1)
    #expect(recorder.record { $0.readAuthHeaders.last } == "Bearer read-tok-1")

    // Second read at t=11s must mint a fresh token (single-use jti).
    clock.advance(by: 1)
    let second = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
      environment: .production,
      transport: transport
    )
    #expect(second.responseCode == 200)
    #expect(recorder.record { $0.readAuthMints } == 2)
    #expect(recorder.record { $0.readAuthHeaders.last } == "Bearer read-tok-2")

    // Pre-warm again, advance by 38s (at/past maxPrewarmedReadAuthAge), verify stale slot is discarded.
    await fetcher.warmReadServiceAuth(environment: .production, transport: transport)
    #expect(recorder.record { $0.readAuthMints } == 3)
    clock.advance(by: MLSSpaceBlobFetcher.maxPrewarmedReadAuthAge)

    let third = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
      environment: .production,
      transport: transport
    )
    #expect(third.responseCode == 200)
    #expect(recorder.record { $0.readAuthMints } == 4)
    #expect(recorder.record { $0.readAuthHeaders.last } == "Bearer read-tok-4")
    #expect(Set(recorder.record { $0.readAuthHeaders }).count == 3)
  }

  @Test("invalidateAllCredentials cancels in-flight exchanges, fences stale writes, and clears pre-warmed read auth")
  func invalidateAllCredentialsCancelsInFlightFencesStaleCacheAndClearsPrewarm() async throws {
    let payload = Data("invalidate-blob".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.partridge.conversation/invalidate-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)

    let recorder = ConcurrencyRecorder()
    let exchangeStarted = AsyncGate()
    let releaseFirstExchange = AsyncGate()
    let fetcher = MLSSpaceBlobFetcher()

    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in
        recorder.record { $0.delegationCalls += 1 }
        return "dt-inv"
      },
      mintServiceAuth: { _, lxm in
        if lxm == MLSSpaceBlobFetcher.relaySpaceReadNSID {
          let n = recorder.record { state -> Int in
            state.readAuthMints += 1
            return state.readAuthMints
          }
          return "inv-read-\(n)"
        }
        return "inv-cred"
      },
      performRelayRequest: { request, _ in
        if request.url?.path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          let n = recorder.record { state -> Int in
            state.credentialRelayCalls += 1
            return state.credentialRelayCalls
          }
          if n == 1 {
            exchangeStarted.open()
            await releaseFirstExchange.wait()
            if Task.isCancelled {
              recorder.record { $0.exchangeObservedCancellation = true }
            }
            // Deliberately return a 200 response even after cancellation to verify
            // generation fencing prevents stale credentials from repopulating credentialCache.
            let staleBody = #"{"credential":"a.b.stale","expiresAt":"2099-12-31T23:59:59Z"}"#
            return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(staleBody.utf8))
          }
          let freshBody = #"{"credential":"a.b.fresh","expiresAt":"2099-12-31T23:59:59Z"}"#
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(freshBody.utf8))
        }
        let authHeader = request.value(forHTTPHeaderField: "Authorization") ?? ""
        let body = request.httpBody ?? Data()
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let cred = try #require(json["credential"] as? String)
        recorder.record {
          $0.readRelayCalls += 1
          $0.readAuthHeaders.append(authHeader)
          $0.readCredentials.append(cred)
        }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    // Pre-warm a read token, then start an in-flight credential exchange.
    await fetcher.warmReadServiceAuth(environment: .production, transport: transport)
    #expect(recorder.record { $0.readAuthMints } == 1)

    let staleFetchTask = Task {
      try await fetcher.fetchEncryptedBlob(
        blobId: locator,
        actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
        environment: .production,
        transport: transport
      )
    }

    await exchangeStarted.wait()
    // Pre-warm another slot (after staleFetchTask popped the first one) to confirm invalidation drops it.
    await fetcher.warmReadServiceAuth(environment: .production, transport: transport)
    #expect(recorder.record { $0.readAuthMints } == 2)

    await fetcher.invalidateAllCredentials()
    releaseFirstExchange.open()

    await #expect(throws: CancellationError.self) {
      _ = try await staleFetchTask.value
    }
    #expect(recorder.record { $0.exchangeObservedCancellation })

    // Next fetch must not see the stale credential or the invalidated pre-warmed read token.
    let freshResult = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
      environment: .production,
      transport: transport
    )
    #expect(freshResult.responseCode == 200)
    #expect(freshResult.data == payload)
    #expect(recorder.record { $0.credentialRelayCalls } == 2)
    #expect(recorder.record { $0.readCredentials } == ["a.b.fresh"])
    #expect(recorder.record { $0.readAuthMints } == 3)
    #expect(recorder.record { $0.readAuthHeaders } == ["Bearer inv-read-3"])
  }

  @Test("Cancelling one awaiting caller throws CancellationError promptly without aborting sibling callers")
  func cancellingOneCallerDoesNotAbortSharedCredentialExchange() async throws {
    let payload = Data("cancel-isolation-blob".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.partridge.conversation/cancel-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)

    let recorder = ConcurrencyRecorder()
    let bothCallersJoined = AsyncBarrier(parties: 3)
    let releaseExchange = AsyncGate()
    let fetcher = MLSSpaceBlobFetcher()

    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in
        recorder.record { $0.delegationCalls += 1 }
        return "dt-cancel"
      },
      mintServiceAuth: { _, lxm in
        if lxm == MLSSpaceBlobFetcher.relaySpaceReadNSID {
          let n = recorder.record { state -> Int in
            state.readAuthMints += 1
            return state.readAuthMints
          }
          await bothCallersJoined.arriveAndWait()
          return "cancel-read-\(n)"
        }
        return "cancel-cred"
      },
      performRelayRequest: { request, _ in
        if request.url?.path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          recorder.record { $0.credentialRelayCalls += 1 }
          await releaseExchange.wait()
          if Task.isCancelled {
            recorder.record { $0.exchangeObservedCancellation = true }
            throw CancellationError()
          }
          let body = #"{"credential":"hdr.eyJleHAiOjQxMDI0NDQ4MDB9.shared","expiresAt":"2099-12-31T23:59:59Z"}"#
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(body.utf8))
        }
        recorder.record { $0.readRelayCalls += 1 }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    let cancelledCaller = Task {
      try await fetcher.fetchEncryptedBlob(
        blobId: locator,
        actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
        environment: .production,
        transport: transport
      )
    }
    let siblingCaller = Task {
      try await fetcher.fetchEncryptedBlob(
        blobId: locator,
        actorDeviceId: "550e8400-e29b-41d4-a716-446655440000",
        environment: .production,
        transport: transport
      )
    }

    // Wait until both callers have entered the cold-cache path and joined the shared exchange.
    await bothCallersJoined.arriveAndWait()

    // Cancel the first caller BEFORE releasing the shared credential exchange.
    cancelledCaller.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await cancelledCaller.value
    }

    // Now release the shared exchange; sibling caller must still succeed.
    releaseExchange.open()
    let siblingResult = try await siblingCaller.value
    #expect(siblingResult.responseCode == 200)
    #expect(siblingResult.data == payload)
    #expect(!recorder.record { $0.exchangeObservedCancellation })
    #expect(recorder.record { $0.delegationCalls } == 1)
    #expect(recorder.record { $0.credentialRelayCalls } == 1)
    #expect(recorder.record { $0.readRelayCalls } == 1)
  }

  // MARK: - MLSImageCache Disk Persistence Tests

  @Test("MLSImageCache persists, retrieves, and removes Space blob locators containing slashes and pipes")
  func imageCacheHandlesSpaceLocators() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("mls-image-cache-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let cache = MLSImageCache(baseCacheDir: tempDir)
    let userDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let spaceLocator =
      "at:space/did:web:chat.catbird.blue/blue.catbird.partridge.conversation/019abc-0|did:plc:6x2t6llidn5hj56zhrtd7qnv|bafkreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku"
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

  @Test("Transparent WebP stickers stay transparent on the encrypted PNG attachment path")
  func transparentWebPSticker() throws {
    // Two pixels, one fully transparent and one opaque green, encoded losslessly.
    let original = try #require(Data(base64Encoded: "UklGRh4AAABXRUJQVlA4TBEAAAAvAQAAEA8w/xHzH4wKRPQ/AAA="))
    #expect(MLSImageSender.detectMimeType(from: original) == "image/webp")
    let prepared = try MLSImageSender.prepareImageForUpload(from: original)
    #expect(prepared.contentType == "image/png")
    #expect(prepared.width == 2)
    #expect(prepared.height == 1)
    let source = try #require(CGImageSourceCreateWithData(prepared.data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var rgba = [UInt8](repeating: 0, count: 8)
    try rgba.withUnsafeMutableBytes { pixels in
      let mask = try #require(
        CGContext(
          data: pixels.baseAddress, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      mask.draw(image, in: CGRect(x: 0, y: 0, width: 2, height: 1))
    }
    #expect(rgba[3] == 0)
    #expect(rgba[7] == 255)
  }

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
