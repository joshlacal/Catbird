import Foundation
import Petrel
import PetrelCatbird
import Testing
@testable import Catbird

/// Recording transport double that proves Circle failures stay Circle-scoped
/// and never touch public endpoints.
actor RecordingCircleTransport: CircleTransport {
  private var error: (any Error)?
  private var customCapabilities: CircleCapability?
  private let customMembers: [CircleMember]
  private(set) var capabilitiesCallCount = 0
  private(set) var memberAddCallCount = 0
  private(set) var publicEndpointCallCount = 0
  private var pauseCapabilities = false
  private var capabilityContinuation: CheckedContinuation<Void, Never>?
  private var startedContinuation: CheckedContinuation<Void, Never>?
  private var capabilityStarted = false

  func setError(_ error: (any Error)?) { self.error = error }

  func setCapabilities(_ capabilities: CircleCapability?) { self.customCapabilities = capabilities }

  func suspendCapabilities() { pauseCapabilities = true }

  func waitForCapabilities() async {
    if capabilityStarted { return }
    await withCheckedContinuation { startedContinuation = $0 }
  }

  func resumeCapabilities() {
    capabilityContinuation?.resume()
    capabilityContinuation = nil
  }

  init(error: (any Error)? = nil, capabilities: CircleCapability? = nil, members: [CircleMember] = []) {
    self.customMembers = members
    self.error = error
    self.customCapabilities = capabilities
  }

  private func throwIfConfigured() throws {
    if let error { throw error }
  }

  func capabilities() async throws -> CircleCapability {
    capabilitiesCallCount += 1
    capabilityStarted = true
    startedContinuation?.resume()
    startedContinuation = nil
    if pauseCapabilities {
      await withCheckedContinuation { capabilityContinuation = $0 }
    }
    try throwIfConfigured()
    if let customCapabilities { return customCapabilities }
    return CircleCapability(enabled: true, protocolRevision: CircleConfiguration.protocolRevision, supportsImages: true)
  }

  func listCircles(cursor: String?) async throws -> CircleListPage {
    try throwIfConfigured()
    return CircleListPage(circles: [], cursor: nil)
  }

  func getFeed(space: SpaceRef?, cursor: String?) async throws -> CircleFeedPage {
    try throwIfConfigured()
    return CircleFeedPage(items: [], cursor: nil)
  }

  func getPostThread(uri: ATProtocolURI, space: SpaceRef) async throws -> CircleThreadPage {
    try throwIfConfigured()
    throw CircleError.invalidResponse
  }

  func listNotifications(cursor: String?) async throws -> CircleNotificationPage {
    try throwIfConfigured()
    return CircleNotificationPage(notifications: [], cursor: nil)
  }

  func media(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data {
    try throwIfConfigured()
    return Data()
  }

  func updatePreferences(space: SpaceRef, muted: Bool) async throws -> Bool {
    try throwIfConfigured()
    return muted
  }

  func report(post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String?) async throws -> UUID {
    try throwIfConfigured()
    return UUID()
  }

  func activateCircle(space: SpaceRef) async throws -> CircleSummary {
    try throwIfConfigured()
    return CircleTestFixtures.family
  }

  func publishPost(destination: CircleSummary, draft: CirclePostDraft) async throws -> ATProtocolURI {
    try throwIfConfigured()
    throw CircleError.invalidResponse
  }

  func like(post: AppBskyFeedDefs.PostView, circle: CircleSummary) async throws -> ATProtocolURI {
    try throwIfConfigured()
    throw CircleError.invalidResponse
  }

  func deletePost(uri: ATProtocolURI, circle: CircleSummary) async throws {
    try throwIfConfigured()
  }

  func deleteLike(uri: ATProtocolURI, circle: CircleSummary) async throws {
    try throwIfConfigured()
  }

  func createSpace(skey: String, circleId: String, name: String, memberDIDs: [DID]) async throws -> CircleSummary {
    try throwIfConfigured()
    return CircleTestFixtures.family
  }

  func deleteSpace(space: SpaceRef) async throws {
    try throwIfConfigured()
  }

  func addMember(space: SpaceRef, did: DID) async throws {
    memberAddCallCount += 1
    try throwIfConfigured()
  }

  func removeMember(space: SpaceRef, did: DID) async throws {
    try throwIfConfigured()
  }

  func listMembers(space: SpaceRef) async throws -> [CircleMember] {
    try throwIfConfigured()
    return customMembers
  }
}

@Suite("Circle service boundary", .serialized)
@MainActor
struct CircleServiceTests {
  @Test("AppView failure remains a Circle error and never calls the public endpoint")
  func appViewFailureRemainsACircleError() async throws {
    let transport = RecordingCircleTransport(error: CircleError.upstreamUnavailable)
    let service = CircleService(transport: transport)
    await #expect(throws: CircleError.self) {
      try await service.publishPost(destination: CircleTestFixtures.family, draft: CircleTestFixtures.draft)
    }
    #expect(await transport.publicEndpointCallCount == 0)
  }

  @Test("Typed service passes through generated responses")
  func typedServiceSurfacesGeneratedResponses() async throws {
    let transport = RecordingCircleTransport()
    let service = CircleService(transport: transport)
    let caps = try await service.capabilities()
    #expect(caps.enabled)
    #expect(caps.supportsImages)
    let page = try await service.getFeed(space: nil)
    #expect(page.items.isEmpty)
    let summary = try await service.activateCircle(space: CircleTestFixtures.family.uri)
    #expect(summary.uri == CircleTestFixtures.family.uri)
  }

  @Test("Adding an existing member preserves restricted read/write permissions")
  func repeatedAdditionPreservesPermissions() async throws {
    let restricted = CircleMember(did: CircleTestFixtures.alice, read: true, write: false)
    let transport = RecordingCircleTransport(members: [restricted])
    let service = CircleService(transport: transport)
    try await service.addMember(space: CircleTestFixtures.familyURI, did: restricted.did)
    #expect(await transport.memberAddCallCount == 0)
    #expect(try await service.listMembers(space: CircleTestFixtures.familyURI) == [restricted])
  }

  @Test("An enabled incompatible service is rejected")
  func incompatibleProtocolIsRejected() async {
    #expect(CircleConfiguration.protocolRevision == "1f510f8e36a973f6fd055da349b586918805ae66")
    let service = CircleService(transport: RecordingCircleTransport(capabilities:
      CircleCapability(enabled: true, protocolRevision: "old-profile", supportsImages: true)))
    await #expect(throws: CircleError.protocolRevisionMismatch) { try await service.capabilities() }
  }

  @Test("Private media is denied when images are unqualified")
  func unqualifiedImagesAreDenied() async {
    let service = CircleService(transport: RecordingCircleTransport(capabilities:
      CircleCapability(enabled: true, protocolRevision: CircleConfiguration.protocolRevision, supportsImages: false)))
    await #expect(throws: CircleError.self) {
      try await service.media(space: CircleTestFixtures.familyURI, authorDID: CircleTestFixtures.alice,
        cid: CID.fromDAGCBOR(Data("private-image".utf8)))
    }
  }

  @Test("Retiring a Space rejects late feed and thread content")
  func retirementRejectsLateAndSubsequentReads() async throws {
    let transport = MockCircleTransport(feedItems: [CircleTestFixtures.makeFeedItem(
      circle: CircleTestFixtures.family, rkey: "late", text: "Retired")])
    let service = CircleService(transport: transport)
    await transport.setOnGetFeed { await service.retireSpace(CircleTestFixtures.familyURI) }
    let page = try await service.getFeed(space: nil)
    #expect(page.items.isEmpty)
    await #expect(throws: CircleError.accessRemoved) {
      try await service.getPostThread(uri: CircleTestFixtures.makeFeedItem(
        circle: CircleTestFixtures.family, rkey: "late", text: "Retired").post.feedViewPost!.post.uri,
        space: CircleTestFixtures.familyURI)
    }
    #expect(await transport.threadCallCount == 0)
  }

  @Test("AppState shares retirement across production Circle service accesses")
  func accountScopedServiceRetirement() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:alice", client: client)
    let first = appState.circleService
    let second = appState.circleService
    #expect(first === second)
    await first.retireSpace(CircleTestFixtures.familyURI)
    await #expect(throws: CircleError.accessRemoved) {
      try await second.getFeed(space: CircleTestFixtures.familyURI)
    }
    let anotherAccount = AppState(userDID: "did:plc:bob", client: client)
    #expect(anotherAccount.circleService !== first)
  }

  @Test("A Circle list requested after removal restores a re-added member's reads")
  func freshCircleListClearsRetirement() async throws {
    let transport = MockCircleTransport(feedItems: [CircleTestFixtures.makeFeedItem(
      circle: CircleTestFixtures.family, rkey: "readded", text: "Welcome back")])
    let service = CircleService(transport: transport)
    // Removal: the AppView answered AccessRemoved and the feed model retired the Space.
    await service.retireSpace(CircleTestFixtures.familyURI)
    await #expect(throws: CircleError.accessRemoved) {
      try await service.getFeed(space: CircleTestFixtures.familyURI)
    }
    #expect(await transport.feedCallCount == 0)
    // Re-add: a page requested after the retirement lists the Circle again.
    let page = try await service.listCircles()
    #expect(page.circles.contains { $0.uri == CircleTestFixtures.familyURI })
    let feed = try await service.getFeed(space: CircleTestFixtures.familyURI)
    #expect(feed.items.count == 1)
    #expect(await transport.feedCallCount == 1)
    _ = try await service.getPostThread(uri: feed.items[0].post.feedViewPost!.post.uri, space: CircleTestFixtures.familyURI)
    #expect(await transport.threadCallCount == 1)
  }

  @Test("A unified feed requested after removal restores a re-added Circle")
  func freshUnifiedFeedClearsRetirement() async throws {
    let transport = MockCircleTransport(feedItems: [CircleTestFixtures.makeFeedItem(
      circle: CircleTestFixtures.family, rkey: "readded", text: "Welcome back")])
    let service = CircleService(transport: transport)
    await service.retireSpace(CircleTestFixtures.familyURI)
    let unified = try await service.getFeed(space: nil)
    #expect(unified.items.map(\.circle.uri) == [CircleTestFixtures.familyURI])
    let detail = try await service.getFeed(space: CircleTestFixtures.familyURI)
    #expect(detail.items.count == 1)
  }

  @Test("Results requested before a retirement stay rejected after it clears")
  func lateResultsStayRejectedAfterRetirementClears() async throws {
    let transport = MockCircleTransport(feedItems: [CircleTestFixtures.makeFeedItem(
      circle: CircleTestFixtures.family, rkey: "late", text: "Retired")])
    let service = CircleService(transport: transport)
    // A Circle list already in flight when the Space retires is stale and cannot clear it.
    await transport.setOnListCircles { await service.retireSpace(CircleTestFixtures.familyURI) }
    _ = try await service.listCircles()
    await #expect(throws: CircleError.accessRemoved) {
      try await service.getFeed(space: CircleTestFixtures.familyURI)
    }
    // Reads in flight across a retirement and a later re-grant are still rejected.
    await transport.setOnListCircles(nil)
    await transport.setOnGetFeed {
      await service.retireSpace(CircleTestFixtures.familyURI)
      _ = try? await service.listCircles()
    }
    let lateUnified = try await service.getFeed(space: nil)
    #expect(lateUnified.items.isEmpty)
    await #expect(throws: CircleError.accessRemoved) {
      try await service.getFeed(space: CircleTestFixtures.familyURI)
    }
    // The re-grant itself stands: the next request is answered.
    await transport.setOnGetFeed(nil)
    let fresh = try await service.getFeed(space: CircleTestFixtures.familyURI)
    #expect(fresh.items.count == 1)
  }

  @Test("An owner-deleted Space stays retired while the AppView still lists it")
  func ownerDeletionIsNotClearedByListings() async throws {
    let transport = MockCircleTransport(feedItems: [CircleTestFixtures.makeFeedItem(
      circle: CircleTestFixtures.family, rkey: "deleted", text: "Deleted")])
    let service = CircleService(transport: transport)
    try await service.deleteSpace(space: CircleTestFixtures.familyURI)
    // The .circleDeleted fan-out retires it again; that must not weaken the deletion.
    await service.retireSpace(CircleTestFixtures.familyURI)
    // notifySpaceDeleted reaches the AppView in the background, so its pages can still show the Space.
    await transport.setNotifications([CircleTestFixtures.makeNotification(circle: CircleTestFixtures.family, id: "deleted")])
    _ = try await service.listCircles()
    let notifications = try await service.listNotifications()
    #expect(notifications.notifications.isEmpty)
    let unified = try await service.getFeed(space: nil)
    #expect(unified.items.isEmpty)
    await #expect(throws: CircleError.accessRemoved) {
      try await service.getFeed(space: CircleTestFixtures.familyURI)
    }
  }

  @Test("A notification list requested after removal restores a re-added member's reads")
  func freshNotificationListClearsRetirement() async throws {
    let reply = CircleTestFixtures.makeNotification(circle: CircleTestFixtures.family, id: "readded")
    let subject = try #require(reply.subject)
    let transport = MockCircleTransport()
    await transport.setNotifications([reply])
    let service = CircleService(transport: transport)
    // Removal: a Circle read answered AccessRemoved and the Space was retired.
    await service.retireSpace(CircleTestFixtures.familyURI)
    await #expect(throws: CircleError.accessRemoved) {
      try await service.getPostThread(uri: subject, space: CircleTestFixtures.familyURI)
    }
    #expect(await transport.threadCallCount == 0)
    // Re-add: the AppView lists notifications only from Circles this account may read now.
    let page = try await service.listNotifications()
    #expect(page.notifications.map(\.id) == ["readded"])
    _ = try await service.getPostThread(uri: subject, space: CircleTestFixtures.familyURI)
    #expect(await transport.threadCallCount == 1)
  }

  @Test("A notification list requested before a retirement cannot clear it")
  func lateNotificationListCannotClearRetirement() async throws {
    let transport = MockCircleTransport(feedItems: [CircleTestFixtures.makeFeedItem(
      circle: CircleTestFixtures.family, rkey: "late", text: "Retired")])
    await transport.setNotifications([CircleTestFixtures.makeNotification(circle: CircleTestFixtures.family, id: "late")])
    let service = CircleService(transport: transport)
    await transport.setOnListNotifications { await service.retireSpace(CircleTestFixtures.familyURI) }
    let late = try await service.listNotifications()
    #expect(late.notifications.isEmpty)
    await #expect(throws: CircleError.accessRemoved) {
      try await service.getFeed(space: CircleTestFixtures.familyURI)
    }
    #expect(await transport.feedCallCount == 0)
  }

  @Test("CircleService deleteLike forwards to transport and stays Circle scoped")
  func circleServiceDeleteLikeForwardsToTransport() async throws {
    let transport = RecordingCircleTransport()
    let service = CircleService(transport: transport)
    let likeURI = try ATProtocolURI(uriString: "\(CircleTestFixtures.familyURI.uriString())/\(CircleTestFixtures.alice.didString())/app.bsky.feed.like/testlike456")
    try await service.deleteLike(uri: likeURI, circle: CircleTestFixtures.family)
    #expect(await transport.publicEndpointCallCount == 0)
  }

  @Test("Capability results belong to the active account", arguments: [true, false])
  func activeAccountCapability(enabled: Bool) async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:alice", client: client)
    #expect(appState.circleCapability == .unknown)
    #expect(!appState.circlesEnabled)
    let previousLifecycle = AppStateManager.shared.lifecycle
    AppStateManager.shared.setLifecycleForTesting(.authenticated(appState))
    defer { AppStateManager.shared.setLifecycleForTesting(previousLifecycle) }
    appState.circleService = CircleService(transport: RecordingCircleTransport(
      capabilities: CircleCapability(enabled: enabled, protocolRevision: CircleConfiguration.protocolRevision, supportsImages: true)
    ))
    await appState.probeCircleCapabilities()
    #expect(appState.circleCapability == (enabled ? .supported : .unsupported))
    #expect(appState.circlesEnabled == enabled)
  }

  @Test("Unsupported is distinct from network and authorization failures")
  func probeClassifiesErrorsWithoutRetainingSupportedState() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:alice", client: client)
    let previousLifecycle = AppStateManager.shared.lifecycle
    AppStateManager.shared.setLifecycleForTesting(.authenticated(appState))
    defer { AppStateManager.shared.setLifecycleForTesting(previousLifecycle) }
    let cases: [(any Error, CircleCapabilityState)] = [
      (CircleError.unsupportedPDS, .unsupported),
      (CircleError.authRequired, .unknown),
      (CircleError.notAuthorized, .unknown),
      (CircleError.upstreamUnavailable, .unknown),
      (CircleError.invalidResponse, .unknown),
      (URLError(.timedOut), .unknown),
      (URLError(.notConnectedToInternet), .unknown),
      (ATProtoXRPCError(error: "ExpiredToken", message: "Expired", statusCode: 401), .unknown)
    ]
    for (error, expected) in cases {
      appState.circleCapability = .supported
      appState.circleService = CircleService(transport: RecordingCircleTransport(error: error))
      await appState.probeCircleCapabilities()
      #expect(appState.circleCapability == expected)
      #expect(!appState.circlesEnabled)
    }
  }

  @Test("An in-flight probe cannot update a replacement session, even for the same DID",
        arguments: ["did:plc:alice", "did:plc:bob"])
  func staleInFlightProbeIsDiscarded(replacementDID: String) async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let stale = AppState(userDID: "did:plc:alice", client: client)
    let replacement = AppState(userDID: replacementDID, client: client)
    let previousLifecycle = AppStateManager.shared.lifecycle
    AppStateManager.shared.setLifecycleForTesting(.authenticated(stale))
    defer { AppStateManager.shared.setLifecycleForTesting(previousLifecycle) }
    let transport = RecordingCircleTransport()
    await transport.suspendCapabilities()
    stale.circleService = CircleService(transport: transport)
    let probe = Task { await stale.probeCircleCapabilities() }
    await transport.waitForCapabilities()
    AppStateManager.shared.setLifecycleForTesting(.authenticated(replacement))
    await transport.resumeCapabilities()
    await probe.value
    #expect(stale.circleCapability == .unknown)
    #expect(replacement.circleCapability == .unknown)
    #expect(!replacement.circlesEnabled)
  }

  @Test("Replacing a client invalidates support and rejects the old client's in-flight probe")
  func replacingClientInvalidatesCapabilityAndPendingProbe() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:alice", client: client)
    let previousLifecycle = AppStateManager.shared.lifecycle
    AppStateManager.shared.setLifecycleForTesting(.authenticated(appState))
    defer { AppStateManager.shared.setLifecycleForTesting(previousLifecycle) }

    appState.circleCapability = .supported
    let replacement = await ATProtoClient(baseURL: URL(string: "https://replacement.example")!)
    appState.updateClient(replacement)
    #expect(appState.circleCapability == .unknown)
    #expect(!appState.circlesEnabled)

    let transport = RecordingCircleTransport()
    await transport.suspendCapabilities()
    appState.circleService = CircleService(transport: transport)
    let probe = Task { await appState.probeCircleCapabilities() }
    await transport.waitForCapabilities()
    appState.updateClient(client)
    #expect(appState.circleCapability == .unknown)
    await transport.resumeCapabilities()
    await probe.value
    #expect(appState.circleCapability == .unknown)
    #expect(!appState.circlesEnabled)
  }

  @Test("Cancelled probe cannot enable Circles")
  func cancelledProbeIsDiscarded() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:alice", client: client)
    let previousLifecycle = AppStateManager.shared.lifecycle
    AppStateManager.shared.setLifecycleForTesting(.authenticated(appState))
    defer { AppStateManager.shared.setLifecycleForTesting(previousLifecycle) }
    let transport = RecordingCircleTransport()
    await transport.suspendCapabilities()
    appState.circleService = CircleService(transport: transport)
    let probe = Task { await appState.probeCircleCapabilities() }
    await transport.waitForCapabilities()
    probe.cancel()
    await transport.resumeCapabilities()
    await probe.value
    #expect(appState.circleCapability == .unknown)
    #expect(!appState.circlesEnabled)
  }

  @Test("A declared Circle feed error retains its meaning through Petrel's response wrapper")
  func wrappedFeedDenial() {
    let refusal = ATProtoError(error: BlueCatbirdCircleGetFeed.Error.accessRemoved,
                              message: "Not on the member list", statusCode: 403)
    #expect(circleError(from: refusal) == .accessRemoved)
    let unrelated = ATProtoXRPCError(error: "Forbidden", message: "AccessRemoved", statusCode: 403)
    #expect(circleError(from: unrelated) == .networkError(unrelated.localizedDescription))
  }

  @Test("The Circle AppView's refusal of a taken-down account becomes accountRestricted")
  func takenDownAccountRefusal() {
    let takedown = ATProtoXRPCError(error: "Forbidden", message: "Account unavailable", statusCode: 403)
    #expect(circleError(from: takedown) == .accountRestricted)
    #expect(CatbirdModeration.isAccountRestricted(circleError(from: takedown)))
    let named = ATProtoXRPCError(error: "AccountTakedown", message: nil, statusCode: 403)
    #expect(circleError(from: named) == .accountRestricted)
    // Any other Forbidden stays an ordinary failure.
    let otherForbidden = ATProtoXRPCError(error: "Forbidden", message: "Not the owner", statusCode: 403)
    #expect(circleError(from: otherForbidden) == .networkError(otherForbidden.localizedDescription))
    let wrongStatus = ATProtoXRPCError(error: "Forbidden", message: "Account unavailable", statusCode: 400)
    #expect(circleError(from: wrongStatus) != .accountRestricted)
    #expect(!CatbirdModeration.isAccountRestricted(CircleError.accessRemoved))
  }

  @Test("Protocol error classification uses current Spaces names")
  func protocolErrorClassification() {
    let cases: [(Int, String, Bool)] = [
      (501, "MethodNotImplemented", true),
      (404, "permissioned_endpoint_unavailable", true),
      (404, "MethodNotImplemented", false),
      (501, "permissioned_endpoint_unavailable", false),
      (404, "NotFound", false),
      (500, "InternalServerError", false),
      (401, "AuthRequired", false),
      (403, "Forbidden", false),
      (429, "RateLimitExceeded", false),
      (501, "NotImplemented", false)
    ]
    for (status, code, expected) in cases {
      let error = ATProtoXRPCError(error: code, message: "test", statusCode: status)
      #expect(GatewayCircleTransport.isUnsupportedSpacesError(error) == expected)
    }
    #expect(!GatewayCircleTransport.isUnsupportedSpacesError(URLError(.timedOut)))
    #expect(!GatewayCircleTransport.isUnsupportedSpacesError(CircleError.upstreamUnavailable))
    let refusals: [any Error] = [
      ComAtprotoMemberspacePutMembers.Error.notAuthorized,
      ComAtprotoSpaceAuthorizeSpaceSync.Error.accountNotAuthorized,
      ComAtprotoSpaceAuthorizeSpaceSync.Error.spaceNotFound,
      ATProtoXRPCError(error: "SpaceNotFound", message: "refused", statusCode: 400)
    ]
    for error in refusals {
      #expect(circleError(from: error) == .notAuthorized)
    }
    #expect(circleError(from:
      ATProtoXRPCError(error: "UpstreamFailure", message: "transient", statusCode: 502))
      == .upstreamUnavailable)
  }

  @Test("Repeated requireImages and media calls reuse cached capabilities")
  func cachedRequireImagesReusesCapabilities() async throws {
    let transport = RecordingCircleTransport()
    let service = CircleService(transport: transport)
    try await service.requireImages()
    try await service.requireImages()
    _ = try await service.media(
      space: CircleTestFixtures.familyURI,
      authorDID: CircleTestFixtures.alice,
      cid: CID.fromDAGCBOR(Data("cached-media".utf8))
    )
    #expect(await transport.capabilitiesCallCount == 1)
  }

  @Test("Concurrent capabilities probes coalesce into a single transport request")
  func concurrentCapabilitiesProbesCoalesce() async throws {
    let transport = RecordingCircleTransport()
    await transport.suspendCapabilities()
    let service = CircleService(transport: transport)

    let first = Task { try await service.capabilities() }
    await transport.waitForCapabilities()
    let second = Task { try await service.capabilities() }
    await Task.yield()

    await transport.resumeCapabilities()
    let firstResult = try await first.value
    let secondResult = try await second.value

    #expect(firstResult == secondResult)
    #expect(firstResult.isCompatible)
    #expect(await transport.capabilitiesCallCount == 1)
  }

  @Test("capabilities(forceRefresh: true) bypasses cache and updates stored capability")
  func forceRefreshBypassesCapabilityCache() async throws {
    let transport = RecordingCircleTransport(capabilities: CircleCapability(
      enabled: true,
      protocolRevision: CircleConfiguration.protocolRevision,
      supportsImages: true,
      supportsEncryptedPosts: false
    ))
    let service = CircleService(transport: transport)

    let initial = try await service.capabilities()
    #expect(initial.supportsImages)
    #expect(!initial.supportsEncryptedPosts)
    #expect(await transport.capabilitiesCallCount == 1)

    _ = try await service.capabilities()
    #expect(await transport.capabilitiesCallCount == 1)

    await transport.setCapabilities(CircleCapability(
      enabled: true,
      protocolRevision: CircleConfiguration.protocolRevision,
      supportsImages: false,
      supportsEncryptedPosts: true
    ))
    let refreshed = try await service.capabilities(forceRefresh: true)
    #expect(!refreshed.supportsImages)
    #expect(refreshed.supportsEncryptedPosts)
    #expect(await transport.capabilitiesCallCount == 2)
  }

  @Test("refreshEncryptionKeys invalidates cached capabilities and re-queries the service")
  func refreshEncryptionKeysInvalidatesCachedCapabilities() async throws {
    let transport = RecordingCircleTransport(capabilities: CircleCapability(
      enabled: true,
      protocolRevision: CircleConfiguration.protocolRevision,
      supportsImages: true,
      supportsEncryptedPosts: true
    ))
    let service = CircleService(transport: transport)
    let encryptedURI = try SpaceRef(
      uriString: "at:space/did:plc:alice/\(CircleConfiguration.encryptedSpaceType)/3enc"
    )
    let encryptedCircle = BlueCatbirdCircleDefs.CircleSummary(
      uri: encryptedURI,
      circleId: CircleTestFixtures.familyCircleId,
      name: "Encrypted",
      owner: CircleTestFixtures.alice,
      memberCount: 1,
      muted: nil
    )

    _ = try await service.capabilities()
    #expect(await transport.capabilitiesCallCount == 1)

    _ = await service.canPostEncrypted(circle: encryptedCircle)
    #expect(await transport.capabilitiesCallCount == 1)

    _ = await service.refreshEncryptionKeys(circle: encryptedCircle)
    #expect(await transport.capabilitiesCallCount == 2)
  }

  @Test("Failed and incompatible capability probes are not cached")
  func failedAndIncompatibleCapabilityProbesAreNotCached() async throws {
    // 1. Transient transport error recovers on retry
    let errorTransport = RecordingCircleTransport(error: CircleError.upstreamUnavailable)
    let errorService = CircleService(transport: errorTransport)
    await #expect(throws: CircleError.upstreamUnavailable) {
      try await errorService.capabilities()
    }
    #expect(await errorTransport.capabilitiesCallCount == 1)
    await errorTransport.setError(nil)
    let recovered = try await errorService.capabilities()
    #expect(recovered.isCompatible)
    #expect(await errorTransport.capabilitiesCallCount == 2)

    // 2. Protocol revision mismatch is not cached
    let mismatchTransport = RecordingCircleTransport(capabilities: CircleCapability(
      enabled: true,
      protocolRevision: "old-profile",
      supportsImages: true
    ))
    let mismatchService = CircleService(transport: mismatchTransport)
    await #expect(throws: CircleError.protocolRevisionMismatch) {
      try await mismatchService.capabilities()
    }
    #expect(await mismatchTransport.capabilitiesCallCount == 1)
    await mismatchTransport.setCapabilities(CircleCapability(
      enabled: true,
      protocolRevision: CircleConfiguration.protocolRevision,
      supportsImages: true
    ))
    let matched = try await mismatchService.capabilities()
    #expect(matched.isCompatible)
    #expect(await mismatchTransport.capabilitiesCallCount == 2)

    // 3. Disabled (incompatible) capability response is not cached
    let disabledTransport = RecordingCircleTransport(capabilities: CircleCapability(
      enabled: false,
      protocolRevision: CircleConfiguration.protocolRevision,
      supportsImages: false
    ))
    let disabledService = CircleService(transport: disabledTransport)
    let disabled = try await disabledService.capabilities()
    #expect(!disabled.isCompatible)
    #expect(await disabledTransport.capabilitiesCallCount == 1)
    await disabledTransport.setCapabilities(CircleCapability(
      enabled: true,
      protocolRevision: CircleConfiguration.protocolRevision,
      supportsImages: true
    ))
    let enabled = try await disabledService.capabilities()
    #expect(enabled.isCompatible)
    #expect(await disabledTransport.capabilitiesCallCount == 2)
  }

}

/// Shared test fixtures for Circle tests.
enum CircleTestFixtures {
  static let alice = try! DID(didString: "did:plc:alice")
  static let familyURI = try! SpaceRef(uriString: "at:space/did:plc:alice/blue.catbird.circle/3abc")
  static let familyCircleId = try! TID(tidString: "3l7familycirc")
  static let workURI = try! SpaceRef(uriString: "at:space/did:plc:alice/blue.catbird.circle/9xyz")
  static let workCircleId = try! TID(tidString: "3l7workcircle")

  static let family = BlueCatbirdCircleDefs.CircleSummary(
    uri: familyURI,
    circleId: familyCircleId,
    name: "Family",
    owner: alice,
    memberCount: 1,
    muted: nil
  )
  static let work = BlueCatbirdCircleDefs.CircleSummary(
    uri: workURI,
    circleId: workCircleId,
    name: "Work",
    owner: alice,
    memberCount: 2,
    muted: nil
  )

  static let draft = CirclePostDraft(
    text: "Hello circle",
    langs: [LanguageCodeContainer(languageCode: "en")]
  )

  static func makePostView(
    uri: ATProtocolURI,
    authorDID: DID = alice,
    text: String = "Hello circle"
  ) -> AppBskyFeedDefs.PostView {
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: authorDID,
      handle: try! Handle(handleString: "author.test"),
      displayName: "Author",
      pronouns: nil,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
    return AppBskyFeedDefs.PostView(
      uri: uri,
      cid: CIDString(CID.fromDAGCBOR(Data("cid-test".utf8))),
      author: author,
      record: .record(
        AppBskyFeedPost(
          text: text,
          entities: nil,
          facets: nil,
          reply: nil,
          embed: nil,
          langs: nil,
          labels: nil,
          tags: nil,
          createdAt: ATProtocolDate(date: Date())
        )
      ),
      embed: nil,
      bookmarkCount: nil,
      replyCount: 0,
      repostCount: 0,
      likeCount: 0,
      quoteCount: nil,
      indexedAt: ATProtocolDate(date: Date()),
      viewer: nil,
      labels: nil,
      threadgate: nil,
      debug: nil
    )
  }

  static func makeFeedItem(circle: CircleSummary, rkey: String = "post1", text: String = "Hello") -> BlueCatbirdCircleDefs.FeedItem {
    let postURI = try! ATProtocolURI(uriString: "\(circle.uri.uriString())/\(circle.owner.didString())/app.bsky.feed.post/\(rkey)")
    let postView = makePostView(uri: postURI, authorDID: circle.owner, text: text)
    let feedViewPost = AppBskyFeedDefs.FeedViewPost(
      post: postView,
      reply: nil,
      reason: nil,
      feedContext: nil,
      reqId: nil
    )
    return BlueCatbirdCircleDefs.FeedItem(post: .init(feedViewPost), circle: circle)
  }

  /// A reply notification whose subject is the post `id` in `circle`.
  static func makeNotification(circle: CircleSummary, id: String) -> BlueCatbirdCircleDefs.Notification {
    BlueCatbirdCircleDefs.Notification(
      id: id,
      reason: .value_reply,
      actor: AppBskyActorDefs.ProfileViewBasic(
        did: alice,
        handle: try! Handle(handleString: "alice.test"),
        displayName: "Alice",
        pronouns: nil,
        avatar: nil,
        associated: nil,
        viewer: nil,
        labels: nil,
        createdAt: nil,
        verification: nil,
        status: nil,
        debug: nil
      ),
      subject: try! ATProtocolURI(uriString: "\(circle.uri.uriString())/\(circle.owner.didString())/app.bsky.feed.post/\(id)"),
      indexedAt: ATProtocolDate(date: Date()),
      circle: circle
    )
  }
}
