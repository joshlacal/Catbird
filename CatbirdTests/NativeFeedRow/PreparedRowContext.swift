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
    private let consentKeys: [String]

    init(consent: ExternalMediaConsent, contentSize: UIContentSizeCategory = .large) async throws {
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://playable-link.invalid")))
      // An account of its own, as the choices below are read from the account's saved defaults.
      let accountDID = "did:plc:\(UUID().uuidString.lowercased().filter { $0 != "-" }.prefix(24))"
      let keys = ExternalMediaProvider.allCases.map {
        AppSettingsModel.scopedKey("externalMediaConsent.\($0.rawValue)", accountDID: accountDID)
      }
      for key in keys { UserDefaults.standard.set(consent.rawValue, forKey: key) }
      let state = AppState(userDID: accountDID, client: client, regulatoryChecker: NoAgePrompt())
      #expect(state.appSettings.useWebViewEmbeds)
      #expect(state.appSettings.externalMediaConsent(for: .youtube) == consent)
      consentKeys = keys
      appState = state
      sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      coordinator = NativeFeedRowCoordinator(
        navigationPath: .constant(CatbirdNavigationPath()), appState: appState, sceneContext: sceneContext)
      let scale =
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.scale }.first ?? 3
      traits = UITraitCollection { traits in
        traits.horizontalSizeClass = .compact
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
      for key in consentKeys { UserDefaults.standard.removeObject(forKey: key) }
    }
  }
#endif
