import CatbirdMLSCore
import Foundation

extension AppState {
  /// A new story service for this account over its current client.
  func makeCircleStoryService() -> CircleStoryService {
    CircleStoryService(
      accountDID: userDID,
      dependencies: CircleStoryService.Dependencies(
        transport: GatewayCircleTransport(client: client),
        context: { [weak self] in await self?.circleStoryContext() },
        capability: { [weak self] in
          guard let self else { throw CircleError.clientNotInitialized }
          let service = await MainActor.run { self.circleService }
          return try await service.capabilities()
        },
        authorizePosting: { [weak self] in
          guard let self else { throw CircleError.clientNotInitialized }
          try await MainActor.run { try self.ageAccess.require(.generalContent) }
        }
      )
    )
  }

  /// Retries story deletes left unfinished, at account start and on foreground.
  @MainActor
  func resumeCircleStoryWork() {
    let service = circleStoryService
    Task(priority: .utility) { await service.resumePending() }
  }

  @MainActor
  private func circleStoryContext() -> CircleStoryContext? {
    guard let context = circleEncryptionContext(), let coordinator = mlsCoordinator else { return nil }
    let manager = context.keyManager
    return CircleStoryContext(
      crypto: coordinator.circleStoryCrypto(),
      audience: { try await manager.storyAudience(circle: $0) }
    )
  }
}
