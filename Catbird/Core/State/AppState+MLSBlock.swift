import Foundation

extension AppState {
  /// Opens the MLS coordinator on demand and returns the `MLSBlockCoordinator` when MLS is available.
  @MainActor
  func getOrOpenMLSBlockCoordinator() async -> MLSBlockCoordinator? {
    if let existing = mlsBlockCoordinator { return existing }
    guard await getOrOpenMLSCoordinator() != nil else { return nil }
    return mlsBlockCoordinator
  }

  /// Blocks `did` via MLS on demand or falls back to an idempotent ATProto block.
  ///
  /// Opens the MLS coordinator on demand so pending incoming encrypted chat requests are also
  /// declined when MLS is available. Returns `true` when the account is blocked.
  @MainActor
  func blockAccountWithMLS(did: String) async throws -> Bool {
    try await Self.executeAccountBlock(
      did: did,
      tryMLSBlock: { targetDID in
        guard let coordinator = await self.getOrOpenMLSBlockCoordinator() else { return false }
        try await coordinator.block(did: targetDID)
        return true
      },
      isBlocking: { targetDID in
        await self.graphManager.isBlocking(did: targetDID)
      },
      graphBlock: { targetDID in
        try await self.graphManager.block(did: targetDID)
      }
    )
  }

  @MainActor
  static func executeAccountBlock(
    did: String,
    tryMLSBlock: (String) async throws -> Bool,
    isBlocking: (String) async -> Bool,
    graphBlock: (String) async throws -> Bool
  ) async throws -> Bool {
    if try await tryMLSBlock(did) {
      return true
    }
    if await isBlocking(did) {
      return true
    }
    return try await graphBlock(did)
  }
}
