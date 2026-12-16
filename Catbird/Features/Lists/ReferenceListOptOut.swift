import Foundation
import Petrel
import SwiftUI

/// The record belongs to the viewer and names the backing list, never the pack.
struct ReferenceListOptOutTarget: Equatable {
  let viewer: String
  let list: ATProtocolURI
  let indexedRecord: ATProtocolURI?

  init?(
    viewer: String, creator: String, list: ATProtocolURI,
    purpose: AppBskyGraphDefs.ListPurpose, indexedRecord: ATProtocolURI?
  ) {
    guard purpose == .appbskygraphdefsreferencelist,
      viewer != creator, (try? DID(didString: viewer)) != nil,
      (try? DID(didString: creator)) != nil, list.authority == creator,
      list.collection == AppBskyGraphList.typeIdentifier,
      let key = list.recordKey,
      list.uriString() == "at://\(creator)/\(AppBskyGraphList.typeIdentifier)/\(key)"
    else { return nil }
    self.viewer = viewer
    self.list = list
    self.indexedRecord = indexedRecord
    if let indexedRecord, !ownsRecord(indexedRecord) { return nil }
  }

  func ownsRecord(_ uri: ATProtocolURI) -> Bool {
    guard let key = uri.recordKey else { return false }
    return uri.uriString() == "at://\(viewer)/\(AppBskyGraphReferencelistoptout.typeIdentifier)/\(key)"
  }

  func createInput(now: Date) throws -> ComAtprotoRepoCreateRecord.Input {
    let record = AppBskyGraphReferencelistoptout(subject: list, createdAt: ATProtocolDate(date: now))
    return ComAtprotoRepoCreateRecord.Input(
      repo: try ATIdentifier(string: viewer),
      collection: AppBskyGraphReferencelistoptout.typeNSID,
      record: ATProtocolUnknown.record(record)
    )
  }

  private func write(using client: ATProtoClient, removing record: ATProtocolURI?) async throws -> ATProtocolURI? {
    guard try await client.getDid() == viewer else { throw CancellationError() }
    if let record {
      guard ownsRecord(record), let key = record.recordKey else { throw ListError.invalidResponse }
      let repo = try ATIdentifier(string: viewer)
      let collection = AppBskyGraphReferencelistoptout.typeNSID
      let rkey = try RecordKey(keyString: key)
      // Check the subject before deleting. A stale viewer URI must never
      // remove the user's opt-out for a different pack.
      let (status, current) = try await client.com.atproto.repo.getRecord(
        input: .init(repo: repo, collection: collection, rkey: rkey, cid: nil)
      )
      guard status == 200, let current, current.uri == record,
        current.value.decoded(AppBskyGraphReferencelistoptout.self)?.subject == list
      else {
        throw ListError.invalidResponse
      }
      guard try await client.getDid() == viewer else { throw CancellationError() }
      let (code, _) = try await client.com.atproto.repo.deleteRecord(
        input: .init(repo: repo, collection: collection, rkey: rkey, swapRecord: current.cid)
      )
      guard (200...299).contains(code) else { throw ListError.invalidResponse }
      return nil
    }
    let (code, created) = try await client.com.atproto.repo.createRecord(input: createInput(now: Date()))
    guard (200...299).contains(code), let created else { throw ListError.invalidResponse }
    return created.uri
  }

  @MainActor
  func update(in appState: AppState, removing record: ATProtocolURI?) async throws {
    guard let client = appState.atProtoClient else { throw ListError.clientNotInitialized }
    let store = appState.listManager.referenceListOptOuts
    func isCurrent() -> Bool {
      appState.userDID == viewer && appState.atProtoClient === client
        && AppStateManager.shared.lifecycle.appState === appState
        && appState.listManager.referenceListOptOuts === store
    }
    guard isCurrent() else { throw CancellationError() }
    try await store.update(
      self, removing: record,
      write: { try await write(using: client, removing: record) },
      read: {
        guard isCurrent() else { throw CancellationError() }
        let (status, response) = try await client.app.bsky.graph.getList(
          input: .init(list: list, limit: 1, cursor: nil)
        )
        guard status == 200, let response, response.list.uri == list,
          response.list.purpose == .appbskygraphdefsreferencelist
        else { throw ListError.invalidResponse }
        return response.list.viewer?.referenceListOptOut
      }
    )
    guard isCurrent() else { throw CancellationError() }
  }
}

/// Shared by both routes so returning to a cached list cannot offer a second
/// opt-out while Bluesky's index still reflects the previous value.
@MainActor
@Observable
final class ReferenceListOptOutStore {
  private struct Key: Hashable {
    let viewer: String
    let list: String
    init(_ target: ReferenceListOptOutTarget) {
      viewer = target.viewer
      list = target.list.uriString()
    }
  }

  private struct Receipt {
    let record: ATProtocolURI?
    let date = ContinuousClock.now
  }

  private var receipts: [Key: Receipt] = [:]
  private var pending: Set<Key> = []

  func record(for target: ReferenceListOptOutTarget) -> ATProtocolURI? {
    // Match ListManager's detail cache lifetime. After that a fresh read
    // should also reflect changes made from another device.
    if let receipt = receipts[Key(target)], receipt.date.duration(to: .now) < .seconds(900) {
      return receipt.record
    }
    return target.indexedRecord
  }

  func isPending(_ target: ReferenceListOptOutTarget) -> Bool {
    pending.contains(Key(target))
  }

  func update(
    _ target: ReferenceListOptOutTarget,
    removing existing: ATProtocolURI?,
    delays: [Duration] = [.milliseconds(250), .milliseconds(650), .seconds(1)],
    write: () async throws -> ATProtocolURI?,
    read: () async throws -> ATProtocolURI?
  ) async throws {
    let key = Key(target)
    guard record(for: target) == existing, pending.insert(key).inserted else { throw CancellationError() }
    defer { pending.remove(key) }
    let created = try await write()
    if existing == nil {
      guard let created, target.ownsRecord(created) else { throw ListError.invalidResponse }
    } else if created != nil {
      throw ListError.invalidResponse
    }
    receipts[key] = Receipt(record: created)
    // Duplicate records can be indexed under a different key. Prefer the
    // authoritative URI when visible, retaining the write receipt on lag.
    for delay in delays {
      do {
        try await Task.sleep(for: delay)
        let observed = try await read()
        guard (observed == nil) == (created == nil) else { continue }
        if let observed, !target.ownsRecord(observed) { continue }
        receipts[key] = Receipt(record: observed)
        return
      } catch {
        // An observation failure doesn't undo a confirmed repository write.
        return
      }
    }
  }
}

/// Inline so this remains reachable when UIKit owns the navigation bar.
struct ReferenceListOptOutButton: View {
  let target: ReferenceListOptOutTarget
  let onChange: @MainActor () async -> Void
  @Environment(AppState.self) private var appState
  @State private var confirms = false
  @State private var requestedRecord: ATProtocolURI?
  @State private var failure: String?

  var body: some View {
    let store = appState.listManager.referenceListOptOuts
    let record = store.record(for: target)
    let undo = requestedRecord != nil
    Button {
      requestedRecord = record
      confirms = true
    } label: {
      if store.isPending(target) {
        Label("Updating Starter Pack…", systemImage: "clock")
      } else if record != nil {
        Label("Undo Opt-Out", systemImage: "arrow.uturn.backward")
      } else {
        Label("Opt Out of Starter Pack", systemImage: "person.crop.circle.badge.minus")
      }
    }
    .buttonStyle(.catbird(.outline, size: .md))
    .disabled(store.isPending(target))
    .accessibilityIdentifier("starterPack.optOut")
    .alert(undo ? "Undo opt-out?" : "Opt out of this starter pack?", isPresented: $confirms) {
      Button(undo ? "Undo Opt-Out" : "Opt Out", role: undo ? nil : .destructive) {
        let existing = requestedRecord
        Task {
          do {
            try await target.update(in: appState, removing: existing)
            await onChange()
          } catch is CancellationError {
            // The account or the confirmed action changed.
          } catch {
            failure = UserFacingError.message(for: error, action: String(localized: "update your starter pack opt-out"))
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      if undo {
        Text("You’ll be eligible to appear in this starter pack again.")
      } else {
        Text(
          "Your account will no longer appear in this starter pack. Your opt-out is public. The creator can see it and may remove you from the list."
        )
      }
    }
    .alert(
      "Couldn’t Update Starter Pack",
      isPresented: Binding(
        get: { failure != nil }, set: { if !$0 { failure = nil } }
      )
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(failure ?? "")
    }
  }
}
