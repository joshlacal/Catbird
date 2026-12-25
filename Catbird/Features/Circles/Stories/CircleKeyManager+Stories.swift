import CatbirdMLSCore
import Foundation

extension CircleKeyManager {
  /// What sealing a story needs from the server. Settles the owner's member
  /// list first, as posting does, so the same problems are reported.
  func storyAudience(circle: CircleSummary) async throws -> CircleStoryAudience {
    try await serialized {
      try self.requireOwner(circle)
      let view = try await self.serverView(circle)
      let latest = try await self.prepareOwnerPosting(
        circle: circle, serverLatest: Int(clamping: view.highestKeyVersion))
      return CircleStoryAudience(
        memberDIDs: view.memberDIDs,
        highestKeyVersion: max(view.highestKeyVersion, UInt64(max(latest, 0))))
    }
  }
}
