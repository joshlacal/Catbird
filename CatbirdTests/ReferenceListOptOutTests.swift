import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Reference list and starter pack opt-out")
@MainActor
struct ReferenceListOptOutTests {
  private let viewer = "did:plc:alice"
  private let creator = "did:plc:bob"
  private let list = #atURI("at://did:plc:bob/app.bsky.graph.list/3l7revaaaaaaa")
  private let created = #atURI("at://did:plc:alice/app.bsky.graph.referencelistoptout/3l7revaaaaaab")
  private let indexed = #atURI("at://did:plc:alice/app.bsky.graph.referencelistoptout/3l7revaaaaaac")

  private func target(record: ATProtocolURI? = nil) throws -> ReferenceListOptOutTarget {
    try #require(
      ReferenceListOptOutTarget(
        viewer: viewer, creator: creator, list: list,
        purpose: .appbskygraphdefsreferencelist, indexedRecord: record
      ))
  }

  @Test func onlyNonOwnersOfReferenceListsCanOptOut() {
    for purpose in [AppBskyGraphDefs.ListPurpose.appbskygraphdefscuratelist, .appbskygraphdefsmodlist] {
      #expect(
        ReferenceListOptOutTarget(
          viewer: viewer, creator: creator, list: list, purpose: purpose, indexedRecord: nil
        ) == nil)
    }
    for actor in [creator, ""] {
      #expect(
        ReferenceListOptOutTarget(
          viewer: actor, creator: creator, list: list,
          purpose: .appbskygraphdefsreferencelist, indexedRecord: nil
        ) == nil)
    }
    let packURI = #atURI("at://did:plc:bob/app.bsky.graph.starterpack/3l7revaaaaaaa")
    #expect(
      ReferenceListOptOutTarget(
        viewer: viewer, creator: creator, list: packURI,
        purpose: .appbskygraphdefsreferencelist, indexedRecord: nil
      ) == nil)
  }

  @Test func recordNamesBackingListAndUsesViewersRepository() throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let input = try target().createInput(now: now)
    #expect(input.repo.description == viewer)
    #expect(input.collection == AppBskyGraphReferencelistoptout.typeNSID)
    let value = try #require(input.record.decoded(AppBskyGraphReferencelistoptout.self))
    #expect(value.subject == list)
    #expect(value.createdAt == ATProtocolDate(date: now))
  }

  @Test func undoRejectsForeignOrUnrelatedRecords() {
    for uri in [
      #atURI("at://did:plc:bob/app.bsky.graph.referencelistoptout/3l7revaaaaaac"),
      #atURI("at://did:plc:alice/app.bsky.graph.list/3l7revaaaaaac")
    ] {
      #expect(
        ReferenceListOptOutTarget(
          viewer: viewer, creator: creator, list: list,
          purpose: .appbskygraphdefsreferencelist, indexedRecord: uri
        ) == nil)
    }
  }

  @Test func prefersIndexedRecordAndUndoSurvivesStaleViewerData() async throws {
    let store = ReferenceListOptOutStore()
    let initial = try target()
    var reads = 0
    try await store.update(
      initial, removing: nil, delays: [.zero, .zero],
      write: {
        #expect(store.isPending(initial))
        return created
      },
      read: {
        reads += 1
        return reads == 1 ? nil : indexed
      })
    #expect(reads == 2)
    #expect(store.record(for: initial) == indexed)

    let refreshed = try target(record: indexed)
    try await store.update(refreshed, removing: indexed, delays: [.zero], write: { nil }, read: { indexed })
    #expect(store.record(for: refreshed) == nil)
    #expect(store.record(for: initial) == nil)
    #expect(!store.isPending(refreshed))
  }

  @Test func writeReceiptSurvivesReadFailureAndRejectsStaleConfirmation() async throws {
    let store = ReferenceListOptOutStore()
    let subject = try target()
    try await store.update(
      subject, removing: nil, delays: [.zero], write: { created },
      read: {
        throw ListError.invalidResponse
      })
    #expect(store.record(for: subject) == created)
    await #expect(throws: CancellationError.self) {
      try await store.update(
        subject, removing: nil, delays: [],
        write: {
          Issue.record("Stale confirmation attempted to create another record")
          return created
        }, read: { nil })
    }
    #expect(!store.isPending(subject))
  }

  @Test func rejectedUndoPreservesExistingOptOut() async throws {
    let store = ReferenceListOptOutStore()
    let subject = try target(record: indexed)
    await #expect(throws: ListError.self) {
      try await store.update(
        subject, removing: indexed, delays: [],
        write: {
          throw ListError.permissionDenied
        }, read: { nil })
    }
    #expect(store.record(for: subject) == indexed)
    #expect(!store.isPending(subject))
  }
}
