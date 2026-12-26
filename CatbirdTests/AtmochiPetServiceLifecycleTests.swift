import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Atmochi CID Cache, Deletion Eviction, Cancellation & Suppression", .serialized)
struct AtmochiPetServiceLifecycleTests {
  @Test("Caches sprite by CID across record updates, refreshes changed CID, and evicts on 400/404 deletion")
  func cidCacheHitRefreshAndDeletionEviction() async throws {
    AtmochiStubURLProtocol.reset()
    defer { AtmochiStubURLProtocol.reset() }

    let spriteV1 = try AtmochiTestFixtures.makeValidSpriteSheetPNG(
      bodyTint: .init(red: 198, green: 180, blue: 252, alpha: 255)
    )
    let spriteV2 = try AtmochiTestFixtures.makeValidSpriteSheetPNG(
      bodyTint: .init(red: 132, green: 224, blue: 190, alpha: 255)
    )
    let recordURL = try AtmochiEndpointBuilder.getRecordURL(
      pdsURL: AtmochiTestFixtures.pdsURL,
      ownerDID: AtmochiTestFixtures.aliceDID
    )
    let blobURLV1 = try Self.installBlob(sprite: spriteV1)
    let blobURLV2 = try Self.installBlob(sprite: spriteV2)

    let service = AtmochiPetService(
      resolvePDS: { _, _ in AtmochiTestFixtures.pdsURL },
      fetcher: AtmochiStubURLProtocol.makeFetcher()
    )

    try Self.installRecord(url: recordURL, sprite: spriteV1, form: "partypuff", meals: 5)
    let first = try await service.refreshPet(for: AtmochiTestFixtures.aliceDID, client: nil)
    #expect(Self.extractedPet(first)?.spriteCID == spriteV1.cid)
    #expect(Self.requestCount(for: blobURLV1) == 1)

    // Meal update changes recordCID without changing spriteCID -> 0 extra blob fetches!
    try Self.installRecord(url: recordURL, sprite: spriteV1, form: "partypuff", meals: 6)
    let second = try await service.refreshPet(for: AtmochiTestFixtures.aliceDID, client: nil)
    #expect(Self.extractedPet(second)?.spriteCID == spriteV1.cid)
    #expect(Self.extractedPet(second)?.recordCID != Self.extractedPet(first)?.recordCID)
    #expect(Self.requestCount(for: blobURLV1) == 1)

    // Evolution updates spriteCID -> fetches blobV2 and updates cached pet
    try Self.installRecord(url: recordURL, sprite: spriteV2, form: "inkling", meals: 7)
    let third = try await service.refreshPet(for: AtmochiTestFixtures.aliceDID, client: nil)
    #expect(Self.extractedPet(third)?.spriteCID == spriteV2.cid)
    #expect(Self.requestCount(for: blobURLV2) == 1)

    // Record deleted on PDS (400 RecordNotFound) -> evicts cached pet immediately!
    AtmochiStubURLProtocol.install(
      url: recordURL,
      route: .response(
        statusCode: 400,
        contentType: "application/json",
        body: Data("{\"error\":\"RecordNotFound\"}".utf8)
      )
    )
    let fourth = try await service.refreshPet(for: AtmochiTestFixtures.aliceDID, client: nil)
    #expect(fourth == .notFound)
    #expect(await service.cachedPet(for: AtmochiTestFixtures.aliceDID) == nil)
  }

  @Test("Cancels in-flight task and discards stale cross-profile response when switching profiles")
  @MainActor
  func cancelsAndDiscardsStaleCrossProfileResponses() async throws {
    AtmochiStubURLProtocol.reset()
    defer { AtmochiStubURLProtocol.reset() }

    let aliceSprite = try AtmochiTestFixtures.makeValidSpriteSheetPNG()
    let (aliceRecord, _) = try AtmochiRecordFixtureSpec(
      ownerDID: AtmochiTestFixtures.aliceDID,
      name: "AliceMochi",
      spriteBlobCID: aliceSprite.cid,
      spriteBlobSize: aliceSprite.data.count
    ).encode()
    let aliceRecordURL = try AtmochiEndpointBuilder.getRecordURL(
      pdsURL: AtmochiTestFixtures.pdsURL,
      ownerDID: AtmochiTestFixtures.aliceDID
    )
    _ = try Self.installBlob(sprite: aliceSprite)
    let bobRecordURL = try AtmochiEndpointBuilder.getRecordURL(
      pdsURL: AtmochiTestFixtures.pdsURL,
      ownerDID: AtmochiTestFixtures.bobDID
    )

    let aliceGate = ResolverGate()
    AtmochiStubURLProtocol.install(url: aliceRecordURL, route: .gated(gate: aliceGate, body: aliceRecord))
    AtmochiStubURLProtocol.install(
      url: bobRecordURL,
      route: .response(statusCode: 404, contentType: "application/json", body: Data("{}".utf8))
    )

    let service = AtmochiPetService(
      resolvePDS: { _, _ in AtmochiTestFixtures.pdsURL },
      fetcher: AtmochiStubURLProtocol.makeFetcher()
    )
    let controller = AtmochiProfilePetController(service: service)

    let aliceTask = Task {
      await controller.load(ownerDID: AtmochiTestFixtures.aliceDID, isAllowed: true, client: nil)
    }
    await aliceGate.waitUntilEntered()

    aliceTask.cancel()
    let bobTask = Task {
      await controller.load(ownerDID: AtmochiTestFixtures.bobDID, isAllowed: true, client: nil)
    }
    await bobTask.value
    #expect(controller.activeOwnerDID == AtmochiTestFixtures.bobDID)
    #expect(controller.visiblePet(for: AtmochiTestFixtures.aliceDID, isAllowed: true) == nil)

    aliceGate.open()
    await aliceTask.value
    #expect(controller.activeOwnerDID == AtmochiTestFixtures.bobDID)
    #expect(controller.displayedPet == nil)
    #expect(controller.visiblePet(for: AtmochiTestFixtures.bobDID, isAllowed: true) == nil)
  }

  @Test("Same-profile pull-to-refresh re-validates pet evolution and clears deleted pet without leaving screen")
  @MainActor
  func sameProfilePullToRefreshUpdatesAndEvictsDeletedPet() async throws {
    AtmochiStubURLProtocol.reset()
    defer { AtmochiStubURLProtocol.reset() }

    let sprite = try AtmochiTestFixtures.makeValidSpriteSheetPNG()
    let recordURL = try AtmochiEndpointBuilder.getRecordURL(
      pdsURL: AtmochiTestFixtures.pdsURL,
      ownerDID: AtmochiTestFixtures.aliceDID
    )
    _ = try Self.installBlob(sprite: sprite)
    try Self.installRecord(url: recordURL, sprite: sprite, form: "blob", meals: 1)

    let service = AtmochiPetService(
      resolvePDS: { _, _ in AtmochiTestFixtures.pdsURL },
      fetcher: AtmochiStubURLProtocol.makeFetcher()
    )
    let controller = AtmochiProfilePetController(service: service)

    await controller.load(ownerDID: AtmochiTestFixtures.aliceDID, isAllowed: true, client: nil)
    #expect(controller.visiblePet(for: AtmochiTestFixtures.aliceDID, isAllowed: true)?.form == .blob)

    // Pull-to-refresh #1 on same profile: pet evolved from blob -> partypuff
    try Self.installRecord(url: recordURL, sprite: sprite, form: "partypuff", meals: 10)
    await controller.load(ownerDID: AtmochiTestFixtures.aliceDID, isAllowed: true, client: nil)
    #expect(controller.visiblePet(for: AtmochiTestFixtures.aliceDID, isAllowed: true)?.form == .partypuff)

    // Pull-to-refresh #2 on same profile: owner deleted pet record -> immediately evicted from screen!
    AtmochiStubURLProtocol.install(
      url: recordURL,
      route: .response(statusCode: 404, contentType: "application/json", body: Data("{}".utf8))
    )
    await controller.load(ownerDID: AtmochiTestFixtures.aliceDID, isAllowed: true, client: nil)
    #expect(controller.visiblePet(for: AtmochiTestFixtures.aliceDID, isAllowed: true) == nil)
  }

  @Test("Suppresses pet display on blocked, muted, filtered, concealed, labeler, and age-gated profiles")
  func visibilityPolicySuppressesBlockedMutedAndModeratedProfiles() throws {
    let baseOptions = AtmochiVisibilityOptions(
      isAvatarConcealed: false,
      isLabeler: false,
      allowsGeneralContent: true,
      restrictsMatureContent: false
    )
    let policy = ModerationPolicy(
      accountDID: "did:plc:viewer000000000000000001",
      serverAdultContentEnabled: false,
      contentLabelPrefs: [],
      labelerDIDs: [ModerationFixtures.labelerDID],
      labelerDefinitions: [:],
      isConfirmed: true
    )

    let normal = try AtmochiTestFixtures.makeProfile()
    #expect(AtmochiProfileVisibility.shouldDisplay(profile: normal, options: baseOptions, moderationPolicy: policy))

    let blockURI = try ATProtocolURI(uriString: "at://did:plc:viewer000000000000000001/app.bsky.graph.block/3abc")
    let blocked = try AtmochiTestFixtures.makeProfile(viewer: .init(blocking: blockURI))
    #expect(!AtmochiProfileVisibility.shouldDisplay(profile: blocked, options: baseOptions, moderationPolicy: policy))

    let blockedBy = try AtmochiTestFixtures.makeProfile(viewer: .init(blockedBy: true))
    #expect(!AtmochiProfileVisibility.shouldDisplay(profile: blockedBy, options: baseOptions, moderationPolicy: policy))

    let muted = try AtmochiTestFixtures.makeProfile(viewer: .init(muted: true))
    #expect(!AtmochiProfileVisibility.shouldDisplay(profile: muted, options: baseOptions, moderationPolicy: policy))

    let hideLabel = try ModerationFixtures.label("!hide", uri: AtmochiTestFixtures.aliceDID)
    let hidden = try AtmochiTestFixtures.makeProfile(labels: [hideLabel])
    #expect(!AtmochiProfileVisibility.shouldDisplay(profile: hidden, options: baseOptions, moderationPolicy: policy))

    var concealedOptions = baseOptions
    concealedOptions.isAvatarConcealed = true
    #expect(
      !AtmochiProfileVisibility.shouldDisplay(profile: normal, options: concealedOptions, moderationPolicy: policy))

    var labelerOptions = baseOptions
    labelerOptions.isLabeler = true
    #expect(!AtmochiProfileVisibility.shouldDisplay(profile: normal, options: labelerOptions, moderationPolicy: policy))

    var ageRestrictedOptions = baseOptions
    ageRestrictedOptions.allowsGeneralContent = false
    #expect(
      !AtmochiProfileVisibility.shouldDisplay(profile: normal, options: ageRestrictedOptions, moderationPolicy: policy)
    )
  }

  @Test("Suppressed profile issues zero PDS network calls")
  @MainActor
  func suppressedProfileIssuesZeroNetworkCalls() async throws {
    AtmochiStubURLProtocol.reset()
    defer { AtmochiStubURLProtocol.reset() }

    let service = AtmochiPetService(
      resolvePDS: { _, _ in
        Issue.record("PDS resolution must not run for suppressed profiles")
        return AtmochiTestFixtures.pdsURL
      },
      fetcher: AtmochiStubURLProtocol.makeFetcher()
    )
    let controller = AtmochiProfilePetController(service: service)
    await controller.load(ownerDID: AtmochiTestFixtures.aliceDID, isAllowed: false, client: nil)
    #expect(controller.displayedPet == nil)
    #expect(AtmochiStubURLProtocol.recordedRequests().isEmpty)
  }

  private static func installBlob(sprite: (data: Data, cid: String)) throws -> URL {
    let url = try AtmochiEndpointBuilder.getBlobURL(
      pdsURL: AtmochiTestFixtures.pdsURL,
      ownerDID: AtmochiTestFixtures.aliceDID,
      cid: sprite.cid
    )
    AtmochiStubURLProtocol.install(
      url: url,
      route: .response(statusCode: 200, contentType: "image/png", body: sprite.data)
    )
    return url
  }

  private static func installRecord(
    url: URL,
    sprite: (data: Data, cid: String),
    form: String,
    meals: Int
  ) throws {
    let (recordData, _) = try AtmochiRecordFixtureSpec(
      form: form,
      spriteBlobCID: sprite.cid,
      spriteBlobSize: sprite.data.count,
      extraFields: ["totalMeals": meals]
    ).encode()
    AtmochiStubURLProtocol.install(
      url: url,
      route: .response(statusCode: 200, contentType: "application/json", body: recordData)
    )
  }

  private static func extractedPet(_ outcome: AtmochiLookupOutcome) -> VerifiedAtmochiPet? {
    if case .present(let pet) = outcome { return pet }
    return nil
  }

  private static func requestCount(for url: URL) -> Int {
    AtmochiStubURLProtocol.recordedRequests().filter { $0.url == url }.count
  }
}
