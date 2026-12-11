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

  // MARK: - Concurrency, Coalescing & Single-Use Read Auth Tests

  private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
      let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
        guard !isOpen else { return [] }
        isOpen = true
        let current = waiters
        waiters.removeAll()
        return current
      }
      for waiter in toResume {
        waiter.resume()
      }
    }

    func wait() async {
      let alreadyOpen = lock.withLock { isOpen }
      if alreadyOpen { return }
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
  }

  private final class AsyncBarrier: @unchecked Sendable {
    struct TimeoutError: Error {}

    private let lock = NSLock()
    private let targetCount: Int
    private var arrivedCount = 0
    private var waiters: [CheckedContinuation<Void, Error>] = []
    private var completed = false

    init(count: Int) {
      self.targetCount = count
    }

    func arriveAndWait(timeoutNanoseconds: UInt64 = 2_000_000_000) async throws {
      try await withCheckedThrowingContinuation { continuation in
        let toResume: [CheckedContinuation<Void, Error>]? = lock.withLock {
          if completed {
            return [continuation]
          }
          arrivedCount += 1
          waiters.append(continuation)
          if arrivedCount >= targetCount {
            completed = true
            let current = waiters
            waiters.removeAll()
            return current
          }
          return nil
        }
        if let toResume {
          for waiter in toResume {
            waiter.resume()
          }
          return
        }
        Task.detached { [weak self] in
          try? await Task.sleep(nanoseconds: timeoutNanoseconds)
          self?.failWithTimeout()
        }
      }
    }

    private func failWithTimeout() {
      let toFail: [CheckedContinuation<Void, Error>] = lock.withLock {
        guard !completed else { return [] }
        completed = true
        let current = waiters
        waiters.removeAll()
        return current
      }
      for waiter in toFail {
        waiter.resume(throwing: TimeoutError())
      }
    }
  }

  private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
      self.current = initial
    }

    func now() -> Date {
      lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
      lock.withLock { current = current.addingTimeInterval(seconds) }
    }
  }

  private final class ConcurrencyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    var delegationCalls = 0
    var credentialServiceAuthCalls = 0
    var readServiceAuthCalls = 0
    var credentialRelayCalls = 0
    var readRelayCalls = 0
    var readAuthHeaders: [String] = []
    var observedCancellationInTransport = false

    func withLock<T>(_ body: (ConcurrencyRecorder) -> T) -> T {
      lock.withLock { body(self) }
    }
  }

  @Test("Concurrent cold-cache stampede coalesces into one credential exchange and distinct single-use read tokens")
  func concurrentColdCacheStampedeCoalescesCredentialAndUsesDistinctReadTokens() async throws {
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.labyrinth.conversation/stampede-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let viewerDID = "did:plc:6x2t6llidn5hj56zhrtd7qnv"
    let deviceId = "550e8400-e29b-41d4-a716-446655440000"

    let count = 8
    var payloadsByCID: [String: Data] = [:]
    var locators: [(locator: String, expected: Data)] = []
    for index in 0..<count {
      let data = Data("encrypted-stampede-blob-\(index)".utf8)
      let cid = CID.fromBlob(data)
      payloadsByCID[cid.string] = data
      locators.append((
        MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string),
        data
      ))
    }
    let immutablePayloads = payloadsByCID

    let recorder = ConcurrencyRecorder()
    let allCallersStarted = AsyncGate()
    let fetcher = MLSSpaceBlobFetcher()

    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { viewerDID },
      getDelegationToken: { _ in
        recorder.withLock { $0.delegationCalls += 1 }
        // Hold the shared credential exchange until all 8 callers have entered and started their read auth.
        await allCallersStarted.wait()
        return "dt-stampede-1"
      },
      mintServiceAuth: { _, lxm in
        let tokenNumber: Int = recorder.withLock { state in
          if lxm == MLSSpaceBlobFetcher.relaySpaceCredentialNSID {
            state.credentialServiceAuthCalls += 1
            return state.credentialServiceAuthCalls
          }
          state.readServiceAuthCalls += 1
          if state.readServiceAuthCalls >= count {
            allCallersStarted.open()
          }
          return state.readServiceAuthCalls
        }
        return "jti-\(lxm)-\(tokenNumber)"
      },
      performRelayRequest: { request, _ in
        let path = request.url?.path ?? ""
        if path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          recorder.withLock { $0.credentialRelayCalls += 1 }
          let body = #"{"credential":"hdr.eyJleHAiOjQxMDI0NDQ4MDB9.sig-stampede","expiresAt":"2099-12-31T23:59:59Z"}"#
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(body.utf8))
        }
        if path == "/xrpc/blue.catbird.chat.relaySpaceRead" {
          let authHeader = try #require(request.value(forHTTPHeaderField: "Authorization"))
          let json = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
          let query = try #require(json["query"] as? String)
          let cidParam = query.split(separator: "&").first?.replacingOccurrences(of: "cid=", with: "") ?? ""
          let payload = try #require(immutablePayloads[cidParam])
          recorder.withLock {
            $0.readRelayCalls += 1
            $0.readAuthHeaders.append(authHeader)
          }
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
        }
        Issue.record("Unexpected relay path: \(path)")
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 500, data: Data())
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    let results = try await withThrowingTaskGroup(of: (Int, Int, Data?).self) { group in
      for (index, item) in locators.enumerated() {
        group.addTask {
          let (code, data) = try await fetcher.fetchEncryptedBlob(
            blobId: item.locator,
            actorDeviceId: deviceId,
            environment: .production,
            transport: transport
          )
          return (index, code, data)
        }
      }
      var collected: [(Int, Int, Data?)] = []
      for try await result in group {
        collected.append(result)
      }
      return collected
    }

    #expect(results.count == count)
    for (index, code, data) in results {
      #expect(code == 200)
      #expect(data == locators[index].expected)
    }
    let snapshot = recorder.withLock {
      (
        $0.delegationCalls,
        $0.credentialServiceAuthCalls,
        $0.credentialRelayCalls,
        $0.readServiceAuthCalls,
        $0.readRelayCalls,
        $0.readAuthHeaders
      )
    }
    #expect(snapshot.0 == 1)
    #expect(snapshot.1 == 1)
    #expect(snapshot.2 == 1)
    #expect(snapshot.3 == count)
    #expect(snapshot.4 == count)
    #expect(snapshot.5.count == count)
    #expect(Set(snapshot.5).count == count)
  }

  @Test("Concurrent HTTP 401 retries coalesce into a single Space credential refresh")
  func concurrent401RetriesCoalesceIntoSingleCredentialRefresh() async throws {
    let payload = Data("encrypted-401-coalesce-payload".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.labyrinth.conversation/retry-coalesce-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let deviceId = "550e8400-e29b-41d4-a716-446655440000"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)

    let concurrentCallers = 6
    let staleJWT = "hdr.eyJleHAiOjQxMDI0NDQ4MDB9.sig-v1"
    let refreshedJWT = "hdr.eyJleHAiOjQxMDI0NDQ4MDB9.sig-v2"
    let recorder = ConcurrencyRecorder()
    let fourOhOneBarrier = AsyncBarrier(count: concurrentCallers)
    let fetcher = MLSSpaceBlobFetcher()

    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in
        let callNumber = recorder.withLock { state -> Int in
          state.delegationCalls += 1
          return state.delegationCalls
        }
        if callNumber == 2 {
          try await Task.sleep(nanoseconds: 30_000_000)
        }
        return "dt-\(callNumber)"
      },
      mintServiceAuth: { _, lxm in
        let seq = recorder.withLock { state -> Int in
          if lxm == MLSSpaceBlobFetcher.relaySpaceCredentialNSID {
            state.credentialServiceAuthCalls += 1
            return state.credentialServiceAuthCalls
          }
          state.readServiceAuthCalls += 1
          return state.readServiceAuthCalls
        }
        return "jti-\(lxm)-\(seq)"
      },
      performRelayRequest: { request, _ in
        let path = request.url?.path ?? ""
        if path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          let callNumber = recorder.withLock { state -> Int in
            state.credentialRelayCalls += 1
            return state.credentialRelayCalls
          }
          let jwt = callNumber == 1 ? staleJWT : refreshedJWT
          let body = #"{"credential":"\#(jwt)","expiresAt":"2099-12-31T23:59:59Z"}"#
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(body.utf8))
        }
        if path == "/xrpc/blue.catbird.chat.relaySpaceRead" {
          let authHeader = try #require(request.value(forHTTPHeaderField: "Authorization"))
          let json = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
          let cred = try #require(json["credential"] as? String)
          let callIndex = recorder.withLock { state -> Int in
            state.readRelayCalls += 1
            state.readAuthHeaders.append(authHeader)
            return state.readRelayCalls
          }
          // Call 1 primes the cache. Next 6 calls all observe 401 on staleJWT together.
          if callIndex > 1 && cred == staleJWT {
            try await fourOhOneBarrier.arriveAndWait()
            return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 401, data: Data("expired".utf8))
          }
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
        }
        Issue.record("Unexpected relay path: \(path)")
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 500, data: Data())
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    // Prime the cache with staleJWT.
    let prime = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: deviceId,
      environment: .production,
      transport: transport
    )
    #expect(prime.responseCode == 200)
    #expect(recorder.withLock { $0.credentialRelayCalls } == 1)

    // Launch 6 concurrent callers that all receive 401 on staleJWT and must share 1 refresh.
    try await withThrowingTaskGroup(of: (Int, Data?).self) { group in
      for _ in 0..<concurrentCallers {
        group.addTask {
          try await fetcher.fetchEncryptedBlob(
            blobId: locator,
            actorDeviceId: deviceId,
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

    // Subsequent fetch reuses refreshedJWT without triggering another credential exchange.
    let followUp = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: deviceId,
      environment: .production,
      transport: transport
    )
    #expect(followUp.responseCode == 200)
    #expect(followUp.data == payload)

    let snapshot = recorder.withLock {
      ($0.delegationCalls, $0.credentialRelayCalls, $0.readAuthHeaders)
    }
    #expect(snapshot.0 == 2)
    #expect(snapshot.1 == 2)
    #expect(Set(snapshot.2).count == snapshot.2.count)
  }

  @Test("Cold-cache exchange overlaps getDelegationToken, relaySpaceCredential auth, and relaySpaceRead auth concurrently")
  func coldCacheCredentialExchangeAndReadAuthOverlapConcurrently() async throws {
    let payload = Data("encrypted-parallel-pds-payload".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.labyrinth.conversation/parallel-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)

    // All three independent PDS calls must enter concurrently for this 3-way barrier to release.
    let pdsBarrier = AsyncBarrier(count: 3)
    let recorder = ConcurrencyRecorder()
    let fetcher = MLSSpaceBlobFetcher()

    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in
        recorder.withLock { $0.delegationCalls += 1 }
        try await pdsBarrier.arriveAndWait()
        return "dt-parallel"
      },
      mintServiceAuth: { _, lxm in
        recorder.withLock { state in
          if lxm == MLSSpaceBlobFetcher.relaySpaceCredentialNSID {
            state.credentialServiceAuthCalls += 1
          } else if lxm == MLSSpaceBlobFetcher.relaySpaceReadNSID {
            state.readServiceAuthCalls += 1
          }
        }
        try await pdsBarrier.arriveAndWait()
        return "jti-\(lxm)-parallel"
      },
      performRelayRequest: { request, _ in
        if request.url?.path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          recorder.withLock { $0.credentialRelayCalls += 1 }
          return MLSSpaceBlobRelayTransport.HTTPResponse(
            statusCode: 200,
            data: Data(#"{"credential":"hdr.eyJleHAiOjQxMDI0NDQ4MDB9.sig-par","expiresAt":"2099-12-31T23:59:59Z"}"#.utf8)
          )
        }
        recorder.withLock { $0.readRelayCalls += 1 }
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
    #expect(recorder.withLock { $0.delegationCalls } == 1)
    #expect(recorder.withLock { $0.credentialServiceAuthCalls } == 1)
    #expect(recorder.withLock { $0.readServiceAuthCalls } == 1)
    #expect(recorder.withLock { $0.credentialRelayCalls } == 1)
    #expect(recorder.withLock { $0.readRelayCalls } == 1)
  }

  @Test("invalidateAllCredentials cancels in-flight exchanges, drops pre-warmed read tokens, and blocks stale cache writes")
  func invalidateAllCredentialsCancelsInFlightAndDropsPrewarmedTokens() async throws {
    let payload = Data("encrypted-invalidate-payload".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.labyrinth.conversation/invalidate-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let viewerDID = "did:plc:6x2t6llidn5hj56zhrtd7qnv"
    let deviceId = "550e8400-e29b-41d4-a716-446655440000"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)

    let exchangeStarted = AsyncGate()
    let releaseStaleExchange = AsyncGate()
    let recorder = ConcurrencyRecorder()
    let fetcher = MLSSpaceBlobFetcher()

    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { viewerDID },
      getDelegationToken: { _ in
        let call = recorder.withLock { state -> Int in
          state.delegationCalls += 1
          return state.delegationCalls
        }
        if call == 1 {
          exchangeStarted.open()
          await releaseStaleExchange.wait()
          if Task.isCancelled {
            recorder.withLock { $0.observedCancellationInTransport = true }
          }
        }
        return "dt-\(call)"
      },
      mintServiceAuth: { _, lxm in
        let seq = recorder.withLock { state -> Int in
          if lxm == MLSSpaceBlobFetcher.relaySpaceCredentialNSID {
            state.credentialServiceAuthCalls += 1
            return state.credentialServiceAuthCalls
          }
          state.readServiceAuthCalls += 1
          return state.readServiceAuthCalls
        }
        return "jti-\(lxm)-\(seq)"
      },
      performRelayRequest: { request, _ in
        if request.url?.path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          let call = recorder.withLock { state -> Int in
            state.credentialRelayCalls += 1
            return state.credentialRelayCalls
          }
          let body = #"{"credential":"hdr.eyJleHAiOjQxMDI0NDQ4MDB9.sig-\#(call)","expiresAt":"2099-12-31T23:59:59Z"}"#
          return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: Data(body.utf8))
        }
        if let auth = request.value(forHTTPHeaderField: "Authorization") {
          recorder.withLock {
            $0.readRelayCalls += 1
            $0.readAuthHeaders.append(auth)
          }
        }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    // Start a cold-cache fetch that blocks inside getDelegationToken.
    let inFlightFetch = Task {
      try await fetcher.fetchEncryptedBlob(
        blobId: locator,
        actorDeviceId: deviceId,
        environment: .production,
        transport: transport
      )
    }

    await exchangeStarted.wait()
    // Pre-warm a single-use read token while the in-flight exchange is paused, then invalidate.
    let warmTask = await fetcher.warmReadServiceAuthIfNeeded(
      accountDID: viewerDID,
      environment: .production,
      transport: transport
    )
    await warmTask?.value
    let preInvalidateReadMints = recorder.withLock { $0.readServiceAuthCalls }

    await fetcher.invalidateAllCredentials()
    releaseStaleExchange.open()

    await #expect(throws: CancellationError.self) {
      _ = try await inFlightFetch.value
    }
    #expect(recorder.withLock { $0.observedCancellationInTransport })

    // Next fetch must run a fresh credential exchange (stale completion was not cached)
    // and must mint a new read auth token (pre-warmed token was dropped by invalidation).
    let freshResult = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: deviceId,
      environment: .production,
      transport: transport
    )
    #expect(freshResult.responseCode == 200)
    #expect(freshResult.data == payload)
    #expect(recorder.withLock { $0.delegationCalls } == 2)
    #expect(recorder.withLock { $0.readServiceAuthCalls } == preInvalidateReadMints + 1)
    let usedAuth = try #require(recorder.withLock { $0.readAuthHeaders.last })
    #expect(usedAuth == "Bearer jti-\(MLSSpaceBlobFetcher.relaySpaceReadNSID)-\(preInvalidateReadMints + 1)")
  }

  @Test("Cancelling one awaiting caller throws promptly without aborting the shared credential exchange")
  func cancellingOneCallerDoesNotAbortSharedCredentialExchange() async throws {
    let payload = Data("encrypted-cancel-isolation-payload".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.labyrinth.conversation/cancel-iso-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let deviceId = "550e8400-e29b-41d4-a716-446655440000"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)

    let exchangeStarted = AsyncGate()
    let bothCallersReady = AsyncGate()
    let releaseExchange = AsyncGate()
    let recorder = ConcurrencyRecorder()
    let fetcher = MLSSpaceBlobFetcher()

    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { "did:plc:6x2t6llidn5hj56zhrtd7qnv" },
      getDelegationToken: { _ in
        recorder.withLock { $0.delegationCalls += 1 }
        exchangeStarted.open()
        await releaseExchange.wait()
        #expect(!Task.isCancelled)
        return "dt-shared"
      },
      mintServiceAuth: { _, lxm in
        let seq = recorder.withLock { state -> Int in
          if lxm == MLSSpaceBlobFetcher.relaySpaceCredentialNSID {
            state.credentialServiceAuthCalls += 1
            return state.credentialServiceAuthCalls
          }
          state.readServiceAuthCalls += 1
          if state.readServiceAuthCalls >= 2 {
            bothCallersReady.open()
          }
          return state.readServiceAuthCalls
        }
        return "jti-\(lxm)-\(seq)"
      },
      performRelayRequest: { request, _ in
        if request.url?.path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          recorder.withLock { $0.credentialRelayCalls += 1 }
          return MLSSpaceBlobRelayTransport.HTTPResponse(
            statusCode: 200,
            data: Data(#"{"credential":"hdr.eyJleHAiOjQxMDI0NDQ4MDB9.sig-shared","expiresAt":"2099-12-31T23:59:59Z"}"#.utf8)
          )
        }
        recorder.withLock { $0.readRelayCalls += 1 }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    let callerA = Task {
      try await fetcher.fetchEncryptedBlob(
        blobId: locator,
        actorDeviceId: deviceId,
        environment: .production,
        transport: transport
      )
    }
    let callerB = Task {
      try await fetcher.fetchEncryptedBlob(
        blobId: locator,
        actorDeviceId: deviceId,
        environment: .production,
        transport: transport
      )
    }

    await exchangeStarted.wait()
    await bothCallersReady.wait()
    // Cancel callerA while both callers are awaiting the shared credential exchange.
    callerA.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await callerA.value
    }

    // Release the shared exchange and verify callerB completes cleanly using the same exchange.
    releaseExchange.open()
    let resultB = try await callerB.value
    #expect(resultB.responseCode == 200)
    #expect(resultB.data == payload)
    #expect(recorder.withLock { $0.delegationCalls } == 1)
    #expect(recorder.withLock { $0.credentialRelayCalls } == 1)
    #expect(recorder.withLock { $0.readRelayCalls } == 1)
  }

  @Test("Pre-warmed relaySpaceRead service-auth token is single-use and respects the 38-second freshness limit")
  func prewarmedReadServiceAuthIsSingleUseAndEnforcesFreshnessLimit() async throws {
    let payload = Data("encrypted-prewarm-payload".utf8)
    let cid = CID.fromBlob(payload)
    let spaceURI = "at:space/did:web:chat.catbird.blue/blue.catbird.labyrinth.conversation/prewarm-0"
    let writerDID = "did:plc:simjzkp2kphgi6zutwqxhyzm"
    let viewerDID = "did:plc:6x2t6llidn5hj56zhrtd7qnv"
    let deviceId = "550e8400-e29b-41d4-a716-446655440000"
    let locator = MLSSpaceBlobLocator.makeLocator(spaceURI: spaceURI, repoDID: writerDID, cid: cid.string)

    let clock = TestClock()
    let recorder = ConcurrencyRecorder()
    let fetcher = MLSSpaceBlobFetcher(nowProvider: { clock.now() })

    let transport = MLSSpaceBlobRelayTransport(
      getAccountDID: { viewerDID },
      getDelegationToken: { _ in
        recorder.withLock { $0.delegationCalls += 1 }
        return "dt-prewarm"
      },
      mintServiceAuth: { _, lxm in
        let seq = recorder.withLock { state -> Int in
          if lxm == MLSSpaceBlobFetcher.relaySpaceCredentialNSID {
            state.credentialServiceAuthCalls += 1
            return state.credentialServiceAuthCalls
          }
          state.readServiceAuthCalls += 1
          return state.readServiceAuthCalls
        }
        return "jti-\(lxm)-\(seq)"
      },
      performRelayRequest: { request, _ in
        if request.url?.path == "/xrpc/blue.catbird.chat.relaySpaceCredential" {
          recorder.withLock { $0.credentialRelayCalls += 1 }
          return MLSSpaceBlobRelayTransport.HTTPResponse(
            statusCode: 200,
            data: Data(#"{"credential":"hdr.eyJleHAiOjQxMDI0NDQ4MDB9.sig-prewarm","expiresAt":"2099-12-31T23:59:59Z"}"#.utf8)
          )
        }
        let auth = try #require(request.value(forHTTPHeaderField: "Authorization"))
        recorder.withLock {
          $0.readRelayCalls += 1
          $0.readAuthHeaders.append(auth)
        }
        return MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: 200, data: payload)
      },
      fetchPersonalMailboxBlob: { _, _, _ in (500, nil) }
    )

    // Warm once; second warm while fresh is a no-op.
    let warm1 = await fetcher.warmReadServiceAuthIfNeeded(
      accountDID: viewerDID,
      environment: .production,
      transport: transport
    )
    await warm1?.value
    let warmNoOp = await fetcher.warmReadServiceAuthIfNeeded(
      accountDID: viewerDID,
      environment: .production,
      transport: transport
    )
    #expect(warmNoOp == nil)
    #expect(recorder.withLock { $0.readServiceAuthCalls } == 1)

    // Fetch 1 consumes the pre-warmed token without minting another read auth token.
    let first = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: deviceId,
      environment: .production,
      transport: transport
    )
    #expect(first.responseCode == 200)
    #expect(recorder.withLock { $0.readServiceAuthCalls } == 1)

    // Fetch 2 must mint a fresh single-use token (never reuses token 1).
    let second = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: deviceId,
      environment: .production,
      transport: transport
    )
    #expect(second.responseCode == 200)
    #expect(recorder.withLock { $0.readServiceAuthCalls } == 2)

    // Warm token 3, then advance clock to the 38-second freshness limit.
    let warm3 = await fetcher.warmReadServiceAuthIfNeeded(
      accountDID: viewerDID,
      environment: .production,
      transport: transport
    )
    await warm3?.value
    #expect(recorder.withLock { $0.readServiceAuthCalls } == 3)

    clock.advance(by: MLSSpaceBlobFetcher.maxPrewarmedReadAuthAge)

    // Fetch 3 must discard expired token 3 and mint fresh token 4.
    let third = try await fetcher.fetchEncryptedBlob(
      blobId: locator,
      actorDeviceId: deviceId,
      environment: .production,
      transport: transport
    )
    #expect(third.responseCode == 200)
    #expect(recorder.withLock { $0.readServiceAuthCalls } == 4)

    let headers = recorder.withLock { $0.readAuthHeaders }
    #expect(headers == [
      "Bearer jti-\(MLSSpaceBlobFetcher.relaySpaceReadNSID)-1",
      "Bearer jti-\(MLSSpaceBlobFetcher.relaySpaceReadNSID)-2",
      "Bearer jti-\(MLSSpaceBlobFetcher.relaySpaceReadNSID)-4",
    ])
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
