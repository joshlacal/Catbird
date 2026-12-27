import CatbirdMLSCore
import Foundation
import OSLog
import Petrel

/// Aggregated relationship snapshots plus whether every batch request succeeded.
struct MLSRelationshipBatchResult: Equatable, Sendable {
  let relationships: [String: MLSContactRelationshipSnapshot]
  let allSucceeded: Bool
}

extension MLSGroupInviteEligibilityResolver {
  static let maxConcurrentRelationshipBatches = 4

  typealias RelationshipChunkFetcher =
    @Sendable (
      _ actorDID: DID,
      _ others: [ATIdentifier]
    ) async throws -> [String: MLSContactRelationshipSnapshot]

  private enum RelationshipBatchError: Error {
    case unexpectedStatus(Int)
  }

  private struct RelationshipChunkOutcome: Sendable {
    let relationships: [String: MLSContactRelationshipSnapshot]
    let succeeded: Bool
  }

  static func resolve(
    dids: [String],
    viewerDID: String,
    fetchCapabilities: @escaping @Sendable ([String]) async -> [String: MLSChatCapabilityInfo],
    fetchRelationships: @escaping @Sendable ([String], String) async -> MLSRelationshipBatchResult
  ) async -> MLSGroupSmartSplitResult {
    let normalizedViewer = viewerDID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var seen = Set<String>()
    let uniqueDIDs =
      dids
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && $0.lowercased() != normalizedViewer && seen.insert($0.lowercased()).inserted }

    guard !uniqueDIDs.isEmpty else { return .empty }

    async let capabilitiesTask = fetchCapabilities(uniqueDIDs)
    async let relationshipsTask = fetchRelationships(uniqueDIDs, viewerDID)

    let (capabilities, relationshipBatch) = await (capabilitiesTask, relationshipsTask)
    // A 2xx response can omit a DID or return notFoundActor. Neither supplies a
    // relationship, so Create must recheck instead of reusing the preview.
    let hasAllRelationships = uniqueDIDs.allSatisfy { did in
      relationshipBatch.relationships[did] != nil || relationshipBatch.relationships[did.lowercased()] != nil
    }
    let isComplete =
      areCapabilitiesComplete(capabilities, for: uniqueDIDs)
      && relationshipBatch.allSucceeded
      && hasAllRelationships
      && !Task.isCancelled

    return MLSGroupSmartSplit.classify(
      orderedDIDs: uniqueDIDs,
      viewerDID: viewerDID,
      capabilities: capabilities,
      relationships: relationshipBatch.relationships,
      isComplete: isComplete
    )
  }

  static func areCapabilitiesComplete(
    _ capabilities: [String: MLSChatCapabilityInfo],
    for dids: [String]
  ) -> Bool {
    dids.allSatisfy { did in
      guard let info = capabilities[did] ?? capabilities[did.lowercased()] else {
        return false
      }
      if case .unknown = info.capability {
        return false
      }
      return true
    }
  }

  static func fetchRelationships(
    dids: [String],
    viewerDID: String,
    client: ATProtoClient?
  ) async -> [String: MLSContactRelationshipSnapshot] {
    await fetchRelationshipsWithStatus(dids: dids, viewerDID: viewerDID, client: client).relationships
  }

  static func fetchRelationships(
    dids: [String],
    viewerDID: String,
    maxConcurrentBatches: Int = maxConcurrentRelationshipBatches,
    fetchChunk: @escaping RelationshipChunkFetcher
  ) async -> [String: MLSContactRelationshipSnapshot] {
    await fetchRelationshipsWithStatus(
      dids: dids,
      viewerDID: viewerDID,
      maxConcurrentBatches: maxConcurrentBatches,
      fetchChunk: fetchChunk
    ).relationships
  }

  static func fetchRelationshipsWithStatus(
    dids: [String],
    viewerDID: String,
    client: ATProtoClient?
  ) async -> MLSRelationshipBatchResult {
    guard !dids.isEmpty else {
      return MLSRelationshipBatchResult(relationships: [:], allSucceeded: true)
    }
    guard let client else {
      return MLSRelationshipBatchResult(relationships: [:], allSucceeded: false)
    }
    return await fetchRelationshipsWithStatus(
      dids: dids,
      viewerDID: viewerDID,
      maxConcurrentBatches: maxConcurrentRelationshipBatches
    ) { actorDID, others in
      let params = AppBskyGraphGetRelationships.Parameters(
        actor: .did(actorDID),
        others: others
      )
      let (code, output) = try await client.app.bsky.graph.getRelationships(input: params)
      guard (200...299).contains(code), let output else {
        throw RelationshipBatchError.unexpectedStatus(code)
      }
      var chunkResults: [String: MLSContactRelationshipSnapshot] = [:]
      chunkResults.reserveCapacity(output.relationships.count)
      for item in output.relationships {
        if case .appBskyGraphDefsRelationship(let rel) = item {
          chunkResults[rel.did.didString()] = MLSContactRelationshipSnapshot(relationship: rel)
        }
      }
      return chunkResults
    }
  }

  static func fetchRelationshipsWithStatus(
    dids: [String],
    viewerDID: String,
    maxConcurrentBatches: Int = maxConcurrentRelationshipBatches,
    fetchChunk: @escaping RelationshipChunkFetcher
  ) async -> MLSRelationshipBatchResult {
    guard !dids.isEmpty else {
      return MLSRelationshipBatchResult(relationships: [:], allSucceeded: true)
    }
    guard !Task.isCancelled, let actorDID = try? DID(didString: viewerDID) else {
      return MLSRelationshipBatchResult(relationships: [:], allSucceeded: false)
    }

    let chunks = relationshipChunks(from: dids)
    guard !chunks.isEmpty else {
      return MLSRelationshipBatchResult(relationships: [:], allSucceeded: false)
    }

    let workerCap = max(1, maxConcurrentBatches)
    var iterator = chunks.makeIterator()
    var results: [String: MLSContactRelationshipSnapshot] = [:]
    var allSucceeded = true
    var completedChunks = 0

    await withTaskGroup(of: RelationshipChunkOutcome.self) { group in
      for _ in 0..<workerCap {
        let scheduled = scheduleRelationshipChunk(
          from: &iterator,
          in: &group,
          actorDID: actorDID,
          fetchChunk: fetchChunk
        )
        guard scheduled else { break }
      }

      while let outcome = await group.next() {
        completedChunks += 1
        if !outcome.succeeded {
          allSucceeded = false
        }
        for (did, snapshot) in outcome.relationships {
          results[did] = snapshot
        }
        _ = scheduleRelationshipChunk(
          from: &iterator,
          in: &group,
          actorDID: actorDID,
          fetchChunk: fetchChunk
        )
      }
    }

    return MLSRelationshipBatchResult(
      relationships: results,
      allSucceeded: allSucceeded && !Task.isCancelled && completedChunks == chunks.count
    )
  }

  private static func relationshipChunks(from dids: [String]) -> [[ATIdentifier]] {
    let batchSize = MLSGroupSmartSplit.relationshipBatchLimit
    var chunks: [[ATIdentifier]] = []
    var index = 0
    while index < dids.count {
      let end = min(index + batchSize, dids.count)
      let otherIdentifiers: [ATIdentifier] = dids[index..<end].compactMap { raw in
        (try? DID(didString: raw)).map { .did($0) }
      }
      if !otherIdentifiers.isEmpty {
        chunks.append(otherIdentifiers)
      }
      index = end
    }
    return chunks
  }

  private static func scheduleRelationshipChunk(
    from iterator: inout IndexingIterator<[[ATIdentifier]]>,
    in group: inout TaskGroup<RelationshipChunkOutcome>,
    actorDID: DID,
    fetchChunk: @escaping RelationshipChunkFetcher
  ) -> Bool {
    guard !Task.isCancelled, let chunk = iterator.next() else { return false }
    group.addTask {
      guard !Task.isCancelled else {
        return RelationshipChunkOutcome(relationships: [:], succeeded: false)
      }
      do {
        let chunkResults = try await fetchChunk(actorDID, chunk)
        return RelationshipChunkOutcome(relationships: chunkResults, succeeded: true)
      } catch {
        logger.warning("getRelationships batch failed: \(error.localizedDescription, privacy: .public)")
        return RelationshipChunkOutcome(relationships: [:], succeeded: false)
      }
    }
    return true
  }
}
