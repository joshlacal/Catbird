import Foundation
import Petrel
import Testing

@testable import Catbird

// MARK: - Shared Stub URLProtocol for Atmochi Tests

final class AtmochiStubURLProtocol: URLProtocol, @unchecked Sendable {
  struct RecordedRequest: Sendable {
    let url: URL
    let headers: [String: String]
  }

  enum Route: Sendable {
    case response(statusCode: Int, contentType: String, body: Data, headers: [String: String] = [:])
    case redirect(statusCode: Int = 302, location: String, extraHeaders: [String: String] = [:])
    case gated(gate: ResolverGate, body: Data, contentType: String = "application/json")
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var routesByURL: [String: Route] = [:]
  nonisolated(unsafe) private static var hostAddresses: [String: [WebFetchURLPolicy.ResolvedAddress]] = [:]
  nonisolated(unsafe) private static var recorded: [RecordedRequest] = []

  static func reset() {
    lock.withLock {
      routesByURL.removeAll()
      hostAddresses.removeAll()
      recorded.removeAll()
    }
  }

  static func install(url: URL, route: Route) {
    lock.withLock {
      routesByURL[url.absoluteString] = route
      if let host = url.host?.lowercased(), hostAddresses[host] == nil {
        hostAddresses[host] = [.v4(WebFetchURLPolicy.IPv4Address(bytes: [93, 184, 216, 34]))]
      }
    }
  }

  static func resolvedAddresses(for host: String) throws -> [WebFetchURLPolicy.ResolvedAddress] {
    let found = lock.withLock { hostAddresses[host.lowercased()] }
    guard let addresses = found else { throw WebFetchURLPolicy.Rejection.unresolvableHost }
    return addresses
  }

  static func recordedRequests() -> [RecordedRequest] {
    lock.withLock { recorded }
  }

  static func makeFetcher(peer: String = "93.184.216.34") -> HardenedURLFetcher {
    HardenedURLFetcher(
      protocolClasses: [AtmochiStubURLProtocol.self],
      resolver: { host in try AtmochiStubURLProtocol.resolvedAddresses(for: host) },
      peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: peer)] },
      metricsTimeout: 0.5
    )
  }

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let capturedHeaders = request.allHTTPHeaderFields ?? [:]
    let route = Self.lock.withLock { () -> Route? in
      Self.recorded.append(RecordedRequest(url: url, headers: capturedHeaders))
      return Self.routesByURL[url.absoluteString]
    }
    guard let route else {
      deliverSimple(url: url, statusCode: 404, contentType: "application/json", body: Data("{}".utf8))
      return
    }
    dispatch(route: route, url: url)
  }

  private func dispatch(route: Route, url: URL) {
    switch route {
    case .redirect(let statusCode, let location, let extraHeaders):
      var headerFields = extraHeaders
      headerFields["Location"] = location
      let response = HTTPURLResponse(
        url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headerFields)!
      var next = URLRequest(url: URL(string: location)!)
      next.httpMethod = "GET"
      client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
    case .response(let statusCode, let contentType, let body, let extraHeaders):
      deliverSimple(url: url, statusCode: statusCode, contentType: contentType, body: body, extraHeaders: extraHeaders)
    case .gated(let gate, let body, let contentType):
      Task {
        await gate.wait()
        self.deliverSimple(url: url, statusCode: 200, contentType: contentType, body: body)
      }
    }
  }

  private func deliverSimple(
    url: URL,
    statusCode: Int,
    contentType: String,
    body: Data,
    extraHeaders: [String: String] = [:]
  ) {
    var headerFields = extraHeaders
    headerFields["Content-Type"] = contentType
    let response = HTTPURLResponse(
      url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headerFields)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

// MARK: - Schema, Sprite Validation & Redirect Security Tests

@Suite("Atmochi Record, Sprite & Redirect Security Validation", .serialized)
struct AtmochiRecordAndSpriteTests {
  @Test("Validates exact owner DID, collection, rkey self, 3x4 24px frames, room URL, and unknown forms/colors")
  func validatesOfficialSchemaAndUnknownOpenValues() throws {
    let sprite = try AtmochiTestFixtures.makeValidSpriteSheetPNG()
    let spec = AtmochiRecordFixtureSpec(
      name: "Nebula",
      form: "moonmoth",
      color: "stardust",
      spriteBlobCID: sprite.cid,
      spriteBlobSize: sprite.data.count,
      extraFields: ["futureField": ["nested": true], "extraScore": 4200]
    )
    let (recordJSON, _) = try spec.encode()

    let verifiedRecord = try AtmochiRecordValidator.validate(
      data: recordJSON,
      expectedOwnerDID: AtmochiTestFixtures.aliceDID
    )
    #expect(verifiedRecord.name == "Nebula")
    #expect(verifiedRecord.form == .unknown("moonmoth"))
    #expect(verifiedRecord.form.displayTitle == "Moonmoth")
    #expect(verifiedRecord.color == .unknown("stardust"))

    let descriptor = try #require(verifiedRecord.spriteDescriptor)
    let decoded = try AtmochiSpriteValidator.validateAndDecode(pngData: sprite.data, descriptor: descriptor)
    #expect(decoded.frames.count == 4 && decoded.frames.allSatisfy { $0.count == 3 })

    for col in 0..<3 {
      let frame = decoded.frame(row: .facingDown, column: col)
      #expect(frame.width == 24 && frame.height == 24)
      #expect(
        AtmochiTestFixtures.samplePixel(in: frame, posX: 11, posY: 22) == AtmochiTestFixtures.columnFootColor(col))
    }

    let roomURL = try #require(
      AtmochiConstants.roomURL(handle: "Alice.Bsky.Social", ownerDID: AtmochiTestFixtures.aliceDID))
    #expect(roomURL.absoluteString == "https://atmochi.pet/@alice.bsky.social")
    let fallbackURL = try #require(
      AtmochiConstants.roomURL(handle: Handle.invalid, ownerDID: AtmochiTestFixtures.aliceDID))
    #expect(fallbackURL.absoluteString == "https://atmochi.pet/@\(AtmochiTestFixtures.aliceDID)")
  }

  @Test("Rejects mismatched owner DID, wrong collection, wrong rkey, and preserves nil sprite when omitted")
  func enforcesExactAuthorityCollectionAndRecordKey() throws {
    let (imposterData, _) = try AtmochiRecordFixtureSpec(ownerDID: AtmochiTestFixtures.imposterDID).encode()
    #expect(throws: AtmochiValidationError.mismatchedRecordURI) {
      _ = try AtmochiRecordValidator.validate(data: imposterData, expectedOwnerDID: AtmochiTestFixtures.aliceDID)
    }

    let wrongCollectionURI = "at://\(AtmochiTestFixtures.aliceDID)/dev.arigonzalez.atmochi.room/self"
    let (wrongCollection, _) = try AtmochiRecordFixtureSpec(uriOverride: wrongCollectionURI).encode()
    #expect(throws: AtmochiValidationError.mismatchedCollection) {
      _ = try AtmochiRecordValidator.validate(data: wrongCollection, expectedOwnerDID: AtmochiTestFixtures.aliceDID)
    }

    let wrongKeyURI = "at://\(AtmochiTestFixtures.aliceDID)/dev.arigonzalez.atmochi.pet/other"
    let (wrongKey, _) = try AtmochiRecordFixtureSpec(uriOverride: wrongKeyURI).encode()
    #expect(throws: AtmochiValidationError.mismatchedRecordKey) {
      _ = try AtmochiRecordValidator.validate(data: wrongKey, expectedOwnerDID: AtmochiTestFixtures.aliceDID)
    }

    let (noSpriteJSON, _) = try AtmochiRecordFixtureSpec(name: "Sprout", form: "blob", color: nil).encode()
    let withoutSprite = try AtmochiRecordValidator.validate(
      data: noSpriteJSON,
      expectedOwnerDID: AtmochiTestFixtures.aliceDID
    )
    #expect(withoutSprite.spriteDescriptor == nil)
    #expect(withoutSprite.form == .blob)

    let sprite = try AtmochiTestFixtures.makeValidSpriteSheetPNG()
    let (omittedUpdatedAtJSON, _) = try AtmochiRecordFixtureSpec(
      spriteBlobCID: sprite.cid,
      spriteBlobSize: sprite.data.count,
      updatedAt: nil
    ).encode()
    let omittedUpdatedAt = try AtmochiRecordValidator.validate(
      data: omittedUpdatedAtJSON,
      expectedOwnerDID: AtmochiTestFixtures.aliceDID
    )
    #expect(omittedUpdatedAt.spriteDescriptor?.updatedAt == nil)
  }

  @Test("Rejects oversized record/blob bytes and invalid 3x4 24px sprite grid geometry")
  func rejectsOversizedBytesAndInvalidGridGeometry() throws {
    let validSprite = try AtmochiTestFixtures.makeValidSpriteSheetPNG()
    let (validRecordData, _) = try AtmochiRecordFixtureSpec(
      spriteBlobCID: validSprite.cid,
      spriteBlobSize: validSprite.data.count
    ).encode()
    let validRecord = try AtmochiRecordValidator.validate(
      data: validRecordData,
      expectedOwnerDID: AtmochiTestFixtures.aliceDID
    )
    let validDescriptor = try #require(validRecord.spriteDescriptor)

    #expect(throws: AtmochiValidationError.oversizedRecord(limit: 128)) {
      _ = try AtmochiRecordValidator.validate(
        data: validRecordData,
        expectedOwnerDID: AtmochiTestFixtures.aliceDID,
        limits: AtmochiValidationLimits(maxRecordBytes: 128)
      )
    }

    #expect(throws: AtmochiValidationError.oversizedSpriteBlob(size: validSprite.data.count, limit: 64)) {
      _ = try AtmochiSpriteValidator.validateAndDecode(
        pngData: validSprite.data,
        descriptor: validDescriptor,
        limits: AtmochiValidationLimits(maxSpritePNGBytes: 64)
      )
    }

    let (badGridJSON, _) = try AtmochiRecordFixtureSpec(
      spriteBlobCID: validSprite.cid,
      spriteBlobSize: validSprite.data.count,
      width: 128, height: 128, columns: 4, rows: 4, frames: 16, frameWidth: 32, frameHeight: 32
    ).encode()
    #expect(throws: AtmochiValidationError.invalidSpriteGeometry) {
      _ = try AtmochiRecordValidator.validate(data: badGridJSON, expectedOwnerDID: AtmochiTestFixtures.aliceDID)
    }
  }

  @Test("Rejects non-PNG signatures, truncated corrupt PNG, CID mismatch, and wrong PNG IHDR dimensions")
  func rejectsCorruptTamperedAndWrongDimensionPNGs() throws {
    let validSprite = try AtmochiTestFixtures.makeValidSpriteSheetPNG()
    let baseDescriptor = AtmochiSpriteSheetDescriptor(
      blobCID: validSprite.cid, mimeType: "image/png", declaredSize: validSprite.data.count,
      width: 72, height: 96, columns: 3, rows: 4, frames: 12, frameWidth: 24, frameHeight: 24,
      animationSpeedMs: 200, updatedAt: "2026-12-26T14:00:00Z"
    )

    let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0] + Array(repeating: UInt8(0x41), count: 64))
    let jpegDescriptor = Self.descriptor(cid: CID.fromBlob(fakeJPEG).string, size: fakeJPEG.count)
    #expect(throws: AtmochiValidationError.invalidPNGSignature) {
      _ = try AtmochiSpriteValidator.validateAndDecode(pngData: fakeJPEG, descriptor: jpegDescriptor)
    }

    let truncatedPNG = Data(validSprite.data.dropLast(10))
    let truncatedDescriptor = Self.descriptor(cid: CID.fromBlob(truncatedPNG).string, size: truncatedPNG.count)
    #expect(throws: AtmochiValidationError.corruptPNGData) {
      _ = try AtmochiSpriteValidator.validateAndDecode(pngData: truncatedPNG, descriptor: truncatedDescriptor)
    }

    var tamperedPNG = validSprite.data
    tamperedPNG[tamperedPNG.count - 5] ^= 0xFF
    #expect(throws: AtmochiValidationError.spriteCIDMismatch) {
      _ = try AtmochiSpriteValidator.validateAndDecode(pngData: tamperedPNG, descriptor: baseDescriptor)
    }

    let wrongDimPNG = try AtmochiTestFixtures.makeValidSpriteSheetPNG(width: 120, height: 120)
    let wrongDimDescriptor = Self.descriptor(cid: wrongDimPNG.cid, size: wrongDimPNG.data.count)
    #expect(throws: AtmochiValidationError.pngDimensionsMismatch(width: 120, height: 120)) {
      _ = try AtmochiSpriteValidator.validateAndDecode(pngData: wrongDimPNG.data, descriptor: wrongDimDescriptor)
    }
  }

  @Test("Strips Authorization, Cookie, and DPoP headers across PDS -> CDN 302 redirects")
  func stripsCredentialsAndCookiesAcrossRedirects() async throws {
    AtmochiStubURLProtocol.reset()
    defer { AtmochiStubURLProtocol.reset() }

    let sanitized = AtmochiEndpointBuilder.sanitizedPublicHeaders([
      "Authorization": "Bearer secret", "Cookie": "sid=secret", "Set-Cookie": "leak=1",
      "DPoP": "proof", "Proxy-Authorization": "Basic abc", "X-Auth-Token": "tok",
      "Sec-Fetch-Site": "cross-site", "Accept": "image/png"
    ])
    #expect(sanitized == ["Accept": "image/png"])
    #expect(throws: AtmochiValidationError.unsafePDSURL) {
      _ = try AtmochiEndpointBuilder.getRecordURL(
        pdsURL: URL(string: "https://user:secret@pds.example")!,
        ownerDID: AtmochiTestFixtures.aliceDID
      )
    }

    let poisonedCookies = try Self.installPoisonedSharedCookies()
    defer {
      for cookie in poisonedCookies {
        HTTPCookieStorage.shared.deleteCookie(cookie)
      }
    }

    let sprite = try AtmochiTestFixtures.makeValidSpriteSheetPNG()
    try Self.installRedirectingPetRoutes(sprite: sprite)

    let service = AtmochiPetService(
      resolvePDS: { _, _ in AtmochiTestFixtures.pdsURL },
      fetcher: AtmochiStubURLProtocol.makeFetcher()
    )
    let outcome = try await service.refreshPet(for: AtmochiTestFixtures.aliceDID, client: nil)
    guard case .present(let pet) = outcome else {
      Issue.record("Expected present pet after redirect, got \(outcome)")
      return
    }
    #expect(pet.spriteCID == sprite.cid)

    let allRequests = AtmochiStubURLProtocol.recordedRequests()
    #expect(allRequests.count == 3)
    for req in allRequests {
      let loweredKeys = Set(req.headers.keys.map { $0.lowercased() })
      #expect(loweredKeys.isDisjoint(with: ["authorization", "cookie", "dpop", "proxy-authorization"]))
    }
  }

  private static func descriptor(cid: String, size: Int) -> AtmochiSpriteSheetDescriptor {
    AtmochiSpriteSheetDescriptor(
      blobCID: cid, mimeType: "image/png", declaredSize: size,
      width: 72, height: 96, columns: 3, rows: 4, frames: 12, frameWidth: 24, frameHeight: 24,
      animationSpeedMs: 200, updatedAt: "2026-12-26T14:00:00Z"
    )
  }

  private static func installPoisonedSharedCookies() throws -> [HTTPCookie] {
    let hosts = [AtmochiTestFixtures.pdsHost, AtmochiTestFixtures.cdnHost]
    return try hosts.map { host in
      let cookie = try #require(
        HTTPCookie(properties: [.domain: host, .path: "/", .name: "auth", .value: "secret", .secure: "TRUE"])
      )
      HTTPCookieStorage.shared.setCookie(cookie)
      return cookie
    }
  }

  private static func installRedirectingPetRoutes(sprite: (data: Data, cid: String)) throws {
    let (recordData, _) = try AtmochiRecordFixtureSpec(
      spriteBlobCID: sprite.cid,
      spriteBlobSize: sprite.data.count
    ).encode()
    let recordURL = try AtmochiEndpointBuilder.getRecordURL(
      pdsURL: AtmochiTestFixtures.pdsURL,
      ownerDID: AtmochiTestFixtures.aliceDID
    )
    let blobURL = try AtmochiEndpointBuilder.getBlobURL(
      pdsURL: AtmochiTestFixtures.pdsURL,
      ownerDID: AtmochiTestFixtures.aliceDID,
      cid: sprite.cid
    )
    let cdnURL = URL(string: "https://\(AtmochiTestFixtures.cdnHost)/blobs/\(sprite.cid).png")!
    AtmochiStubURLProtocol.install(
      url: recordURL,
      route: .response(statusCode: 200, contentType: "application/json", body: recordData)
    )
    AtmochiStubURLProtocol.install(
      url: blobURL,
      route: .redirect(location: cdnURL.absoluteString, extraHeaders: ["Set-Cookie": "track=1; Path=/; Secure"])
    )
    AtmochiStubURLProtocol.install(
      url: cdnURL,
      route: .response(statusCode: 200, contentType: "image/png", body: sprite.data)
    )
  }
}
