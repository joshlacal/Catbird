#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  /// A coordinator that decides and prepares rows as the feed does.
  @MainActor
  struct PreparedRowContext {
    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    let appState: AppState
    let sceneContext: SceneNavigationContext
    let coordinator: NativeFeedRowCoordinator
    let traits: UITraitCollection

    init(consent: ExternalMediaConsent, contentSize: UIContentSizeCategory = .large) async throws {
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://playable-link.invalid")))
      appState = AppState(userDID: "did:plc:playablelink", client: client, regulatoryChecker: NoAgePrompt())
      appState.appSettings.useWebViewEmbeds = true
      appState.appSettings.setExternalMediaConsentForAllProviders(consent)
      sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      coordinator = NativeFeedRowCoordinator(
        navigationPath: .constant(CatbirdNavigationPath()), appState: appState, sceneContext: sceneContext)
      let scale =
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.scale }.first ?? 3
      traits = UITraitCollection { traits in
        traits.displayScale = scale
        traits.preferredContentSizeCategory = contentSize
      }
    }

    func show(_ posts: [CachedFeedViewPost]) {
      let byID = Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) })
      coordinator.beginSnapshot(
        posts: byID, signatures: byID.mapValues(FeedPostContentSignature.init), traits: traits)
      coordinator.didApplySnapshot()
    }

    func content(of post: CachedFeedViewPost, width: CGFloat) throws -> NativeFeedRowContent {
      let row = try #require(coordinator.nativeRow(forPostID: post.id))
      return try #require(coordinator.content(for: row, width: width))
    }

    func tearDown() {
      sceneContext.invalidate()
      appState.cleanup()
    }
  }
#endif
