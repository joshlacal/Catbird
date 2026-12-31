//
//  CircleMemberChunkingRecoveryTests.swift
//  CatbirdTests
//
//  Request-level and ViewModel tests for second-chunk failures, chunk-scoped
//  per-member fallback, partial-success roster refresh, and consistent UI
//  results after retry for both add and remove flows.
//

import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Testing
@testable import Catbird

extension CircleMemberChunkingRequestTests {
  @Test("Plaintext second-chunk failure refreshes displayed roster, preserves permissions, and retries only chunk 2")
  @MainActor
  func plaintextSecondChunkFailureAndRetry() async throws {
    let existing = try DID(didString: "did:plc:existing000")
    let restricted = CircleMember(did: existing, read: true, write: false)
    let newDIDs = try CircleMemberChunkingFixture.makeDIDs(count: 149)
    let transport = try await CircleMemberChunkingFixture.makeTransport(initialRoster: [restricted])
    // Fail the second putMembers request (chunk 2 of 49).
    CircleMemberChunkingURLProtocol.setPutFailureRule { callIndex, _ in callIndex == 1 }

    let service = CircleService(transport: transport)
    let model = CircleManagementViewModel(
      circle: CircleTestFixtures.family, service: service, userDID: CircleTestFixtures.alice.didString()
    )
    await model.loadMembers()
    #expect(model.members == [existing])

    await #expect(throws: CircleError.self) {
      try await model.addMembers(dids: [existing] + newDIDs)
    }

    let beforeRetry = CircleMemberChunkingURLProtocol.recordedPutMembers()
    #expect(beforeRetry.map(\.count) == [100, 49])
    #expect(model.members == [existing] + Array(newDIDs.prefix(100)))
    #expect(model.memberPermissions.first { $0.did == existing } == restricted)

    CircleMemberChunkingURLProtocol.setPutFailureRule(nil)
    try await model.addMembers(dids: [existing] + newDIDs)

    let afterRetry = CircleMemberChunkingURLProtocol.recordedPutMembers()
    #expect(afterRetry.map(\.count) == [100, 49, 49])
    #expect(afterRetry[2] == Array(newDIDs.dropFirst(100)).map { $0.didString() })
    #expect(model.state == .complete)
    #expect(model.members == [existing] + newDIDs)
    let serverRestricted = CircleMemberChunkingURLProtocol.rosterSnapshot().first { $0.did == existing.didString() }
    #expect(serverRestricted?.read == true)
    #expect(serverRestricted?.write == false)
  }

  @Test("Encrypted add second-chunk failure limits fallback to chunk 2 and converges on retry")
  @MainActor
  func encryptedAddSecondChunkFailureAndRetry() async throws {
    let dids = try CircleMemberChunkingFixture.makeDIDs(count: 150)
    let chunk1Set = Set(dids.prefix(100).map { $0.didString() })
    let failingPair = Set(dids.suffix(2).map { $0.didString() })
    let model = try await makeEncryptedChunkingModel(initialMembers: [], confirmed: true)

    CircleMemberChunkingURLProtocol.setPutFailureRule { callIndex, payload in
      callIndex == 1 || (payload.count == 1 && failingPair.contains(payload[0]))
    }

    await #expect(throws: CircleError.self) {
      try await model.addMembers(dids: dids)
    }

    let beforeRetry = CircleMemberChunkingURLProtocol.recordedPutMembers()
    #expect(beforeRetry.prefix(2).map(\.count) == [100, 50])
    let fallbackPayloads = Array(beforeRetry.dropFirst(2))
    #expect(fallbackPayloads.count == 50)
    #expect(fallbackPayloads.allSatisfy { $0.count == 1 && !chunk1Set.contains($0[0]) })
    #expect(model.hasOpenChanges == true)
    #expect(model.pendingBadge(for: dids[0]) == nil)
    #expect(model.pendingBadge(for: dids[149]) == CircleManagementCopy.accessPending)

    CircleMemberChunkingURLProtocol.setPutFailureRule(nil)
    await model.retryPendingNow()

    let afterRetry = CircleMemberChunkingURLProtocol.recordedPutMembers()
    let retryPayloads = Array(afterRetry.dropFirst(beforeRetry.count))
    #expect(retryPayloads.map(\.count) == [2])
    #expect(retryPayloads[0] == dids.suffix(2).map { $0.didString() })
    #expect(model.state == .complete)
    #expect(model.hasOpenChanges == false)
    #expect(model.members == dids)
  }

  @Test("Encrypted remove second-chunk failure limits fallback to chunk 2 and converges on retry")
  @MainActor
  func encryptedRemoveSecondChunkFailureAndRetry() async throws {
    let dids = try CircleMemberChunkingFixture.makeDIDs(count: 150)
    let chunk1Set = Set(dids.prefix(100).map { $0.didString() })
    let failingPair = Set(dids.suffix(2).map { $0.didString() })
    let model = try await makeEncryptedChunkingModel(initialMembers: dids, confirmed: false)
    await model.loadMembers()
    #expect(model.rosterToConfirm != nil)

    CircleMemberChunkingURLProtocol.setRemoveFailureRule { callIndex, payload in
      callIndex == 1 || (payload.count == 1 && failingPair.contains(payload[0]))
    }

    let confirmed = await model.confirmMembers(including: [], newMembersSeeHistory: true)
    #expect(!confirmed)

    let beforeRetry = CircleMemberChunkingURLProtocol.recordedRemoveMembers()
    #expect(beforeRetry.prefix(2).map(\.count) == [100, 50])
    let fallbackPayloads = Array(beforeRetry.dropFirst(2))
    #expect(fallbackPayloads.count == 50)
    #expect(fallbackPayloads.allSatisfy { $0.count == 1 && !chunk1Set.contains($0[0]) })
    #expect(model.hasPendingRemoval == true)
    #expect(model.members == Array(dids.suffix(2)))

    CircleMemberChunkingURLProtocol.setRemoveFailureRule(nil)
    await model.retryPendingNow()

    let afterRetry = CircleMemberChunkingURLProtocol.recordedRemoveMembers()
    let retryPayloads = Array(afterRetry.dropFirst(beforeRetry.count))
    #expect(retryPayloads.map(\.count) == [2])
    #expect(retryPayloads[0] == dids.suffix(2).map { $0.didString() })
    #expect(model.state == .complete)
    #expect(model.hasPendingRemoval == false)
    #expect(model.members.isEmpty)
  }

  @MainActor
  private func makeEncryptedChunkingModel(
    initialMembers: [DID], confirmed: Bool
  ) async throws -> CircleManagementViewModel {
    let roster = initialMembers.map { CircleMember(did: $0, read: true, write: true) }
    let gateway = try await CircleMemberChunkingFixture.makeTransport(
      initialRoster: roster, ownerDID: KeyFixtures.owner.didString()
    )
    let keyTransport = KeyRecordingCircleTransport()
    let transport = HybridEncryptedChunkingTransport(gateway: gateway, keyTransport: keyTransport)
    let crypto = ScriptedCircleCrypto()
    let store = CircleKeyStore(accountDID: KeyFixtures.owner.didString(), keychain: InMemoryCircleKeychain())
    let circleID = KeyFixtures.circle.circleId.description
    if confirmed {
      await crypto.setMembers(circleID, initialMembers.map { $0.didString() })
      await crypto.setCurrentVersion(circleID, 1)
      try await store.store(
        spaceURI: KeyFixtures.space, keyVersion: 1, circleKey: Data(repeating: 1, count: 32),
        createdAt: Date(), reason: "created"
      )
    }
    let manager = CircleKeyManager(crypto: crypto, store: store, transport: transport, ownerDID: KeyFixtures.owner)
    let service = CircleService(transport: transport, keyManager: manager, crypto: crypto)
    let model = CircleManagementViewModel(
      circle: KeyFixtures.circle, service: service, userDID: KeyFixtures.owner.didString()
    )
    if confirmed { await model.loadMembers() }
    return model
  }
}

/// Delegates member-list HTTP calls (`putMembers`, `removeMembers`, `listMembers`)
/// to real `GatewayCircleTransport` while keeping key records in memory.
private actor HybridEncryptedChunkingTransport: CircleTransport {
  let publicEndpointCallCount: Int = 0
  let gateway: GatewayCircleTransport
  let keyTransport: KeyRecordingCircleTransport

  init(gateway: GatewayCircleTransport, keyTransport: KeyRecordingCircleTransport) {
    self.gateway = gateway
    self.keyTransport = keyTransport
  }

  func addMember(space: SpaceRef, did: DID) async throws {
    try await gateway.addMember(space: space, did: did)
  }
  func addMembers(space: SpaceRef, dids: [DID]) async throws {
    try await gateway.addMembers(space: space, dids: dids)
  }
  func removeMember(space: SpaceRef, did: DID) async throws {
    try await gateway.removeMember(space: space, did: did)
  }
  func removeMembers(space: SpaceRef, dids: [DID]) async throws {
    try await gateway.removeMembers(space: space, dids: dids)
  }
  func listMembers(space: SpaceRef) async throws -> [CircleMember] {
    try await gateway.listMembers(space: space)
  }
  func getKeys(space: SpaceRef, sinceVersion: Int?) async throws -> CircleKeysResponse {
    try await keyTransport.getKeys(space: space, sinceVersion: sinceVersion)
  }
  func putKeyRecord(space: SpaceRef, rkey: String, recordJSON: String) async throws -> ATProtocolURI {
    try await keyTransport.putKeyRecord(space: space, rkey: rkey, recordJSON: recordJSON)
  }
  func getKeyRecord(space: SpaceRef, rkey: String) async throws -> CircleStoredKeyRecord? {
    try await keyTransport.getKeyRecord(space: space, rkey: rkey)
  }
  func createEncryptedSpace(skey: String, circleId: String, name: String) async throws -> CircleSummary {
    KeyFixtures.circle
  }
  func createSpace(skey: String, circleId: String, name: String, memberDIDs: [DID]) async throws -> CircleSummary {
    KeyFixtures.circle
  }
  func deleteSpace(space: SpaceRef) async throws {}
  func capabilities() async throws -> CircleCapability {
    CircleCapability(enabled: true, protocolRevision: CircleConfiguration.protocolRevision, supportsImages: true)
  }
  func listCircles(cursor: String?) async throws -> CircleListPage { CircleListPage(circles: [], cursor: nil) }
  func getFeed(space: SpaceRef?, cursor: String?) async throws -> CircleFeedPage {
    CircleFeedPage(items: [], cursor: nil)
  }
  func getPostThread(uri: ATProtocolURI, space: SpaceRef) async throws -> CircleThreadPage {
    throw CircleError.invalidResponse
  }
  func listNotifications(cursor: String?) async throws -> CircleNotificationPage {
    CircleNotificationPage(notifications: [], cursor: nil)
  }
  func media(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data { Data() }
  func updatePreferences(space: SpaceRef, muted: Bool) async throws -> Bool { muted }
  func report(
    post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String?
  ) async throws -> UUID { UUID() }
  func activateCircle(space: SpaceRef) async throws -> CircleSummary { KeyFixtures.circle }
  func publishPost(destination: CircleSummary, draft: CirclePostDraft) async throws -> ATProtocolURI {
    throw CircleError.invalidResponse
  }
  func like(post: AppBskyFeedDefs.PostView, circle: CircleSummary) async throws -> ATProtocolURI {
    throw CircleError.invalidResponse
  }
  func deletePost(uri: ATProtocolURI, circle: CircleSummary) async throws {}
  func deleteLike(uri: ATProtocolURI, circle: CircleSummary) async throws {}
}
