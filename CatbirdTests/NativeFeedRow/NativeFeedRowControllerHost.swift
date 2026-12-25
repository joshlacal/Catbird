#if os(iOS)
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

// MARK: - Feed Controller Host

/// The production feed controller showing `posts` in a window, as `FeedHeaderEnvironmentTests` hosts it.
@MainActor
final class NativeFeedRowControllerHost {
  let controller: FeedCollectionViewControllerIntegrated
  let window: UIWindow
  /// The feed's model; assigning its posts publishes them to the controller as a refresh would.
  let feedModel: FeedModel
  private let state: FeedStateManager
  private let sceneContext: SceneNavigationContext
  private let previousKeyWindow: UIWindow?

  init(appState: AppState, posts: [CachedFeedViewPost], width: CGFloat = 402) throws {
    sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    let viewport = sceneContext.feedViewportStore.state(
      accountDID: appState.userDID, feedIdentifier: FetchType.timeline.identifier)
    let model = FeedModel(feedManager: FeedManager(client: nil, fetchType: .timeline), appState: appState)
    model.posts = posts
    feedModel = model
    state = FeedStateManager(appState: appState, feedModel: model, feedType: .timeline, initialScenePhase: .background)
    state.hasReachedEnd = true
    controller = FeedCollectionViewControllerIntegrated(
      stateManager: state, viewportState: viewport, sceneContext: sceneContext,
        navigationPath: .constant(CatbirdNavigationPath()))
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
    window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: width, height: 800)
    window.rootViewController = controller
    controller.loadViewIfNeeded()
    controller.collectionView.isPrefetchingEnabled = false
    window.isHidden = false
  }

  func tearDown() {
    let becameKey = window.isKeyWindow
    window.isHidden = true
    window.rootViewController = nil
      window.windowScene = nil
    state.cleanup()
    sceneContext.invalidate()
    if becameKey { previousKeyWindow?.makeKey() }
  }

  /// Waits until the feed's first post is on screen in a cell of type `Cell`, and returns it.
  @discardableResult
  func waitForPostCell<Cell: UICollectionViewCell>(
    _ type: Cell.Type, where condition: (Cell) -> Bool = { _ in true }
  ) async throws -> Cell? {
      let deadline = ContinuousClock.now + .seconds(15)
      let minimumAttempts = 10
      var attempts = 0
    var current: UICollectionViewCell?
      while true {
      window.layoutIfNeeded()
      controller.collectionView.layoutIfNeeded()
      current = controller.collectionView.cellForItem(at: IndexPath(item: 0, section: 0))
      if let cell = current as? Cell, condition(cell) { return cell }
        attempts += 1
        if attempts >= minimumAttempts && ContinuousClock.now >= deadline { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("The post's cell is \(current.map { String(describing: Swift.type(of: $0)) } ?? "missing"), not the expected \(Cell.self)")
    return nil
  }
}
#endif
