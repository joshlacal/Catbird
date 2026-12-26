import Foundation
import OSLog
import Petrel

extension MLSGroupInviteEligibilityResolver {
  static let maxConcurrentRelationshipBatches = 4

  typealias RelationshipChunkFetcher = @Sendable (
    _ actorDID: DID,
    _ others: [ATIdentifier]
  ) async throws -> [String: MLSContactRelationshipSnapshot]

  static func fetchRelationships(
    dids: [String],
    viewerDID: String,
    client: ATProtoClient?
  ) async -> [String: MLSContactRelationshipSnapshot] {
    guard let client, !dids.isEmpty else { return [:] }
    return await fetchRelationships(
      dids: dids,
      viewerDID: viewerDID,
      maxConcurrentBatches: maxConcurrentRelationshipBatches
    ) { actorDID, others in
      let params = AppBskyGraphGetRelationships.Parameters(
        actor: .did(actorDID),
        others: others
      )
      let (code, output) = try await client.app.bsky.graph.getRelationships(input: params)
      guard (200...299).contains(code), let output else { return [:] }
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

  static func fetchRelationships(
    dids: [String],
    viewerDID: String,
    maxConcurrentBatches: Int = maxConcurrentRelationshipBatches,
    fetchChunk: @escaping RelationshipChunkFetcher
  ) async -> [String: MLSContactRelationshipSnapshot] {
    guard !dids.isEmpty, !Task.isCancelled else { return [:] }
    guard let actorDID = try? DID(didString: viewerDID) else { return [:] }

    let chunks = relationshipChunks(from: dids)
    guard !chunks.isEmpty else { return [:] }

    let workerCap = max(1, maxConcurrentBatches)
    var iterator = chunks.makeIterator()
    var results: [String: MLSContactRelationshipSnapshot] = [:]

    await withTaskGroup(of: [String: MLSContactRelationshipSnapshot].self) { group in
      for _ in 0..<workerCap {
        let scheduled = scheduleRelationshipChunk(
          from: &iterator,
          in: &group,
          actorDID: actorDID,
          fetchChunk: fetchChunk
        )
        guard scheduled else { break }
      }

      while let chunkResults = await group.next() {
        for (did, snapshot) in chunkResults {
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

    return results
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
    in group: inout TaskGroup<[String: MLSContactRelationshipSnapshot]>,
    actorDID: DID,
    fetchChunk: @escaping RelationshipChunkFetcher
  ) -> Bool {
    guard !Task.isCancelled, let chunk = iterator.next() else { return false }
    group.addTask {
      guard !Task.isCancelled else { return [:] }
      do {
        return try await fetchChunk(actorDID, chunk)
      } catch {
        logger.warning("getRelationships batch failed: \(error.localizedDescription, privacy: .public)")
        return [:]
      }
    }
    return true
  }
}
