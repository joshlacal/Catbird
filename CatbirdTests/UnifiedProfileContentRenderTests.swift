import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@Suite("Unified Profile Content Rendering")
@MainActor
struct UnifiedProfileContentRenderTests {
  @Test("Loaded profile content lays out without runtime metadata recursion")
  func loadedProfileContentLaysOut() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:profile-render-test", client: client)
    let viewModel = ProfileViewModel(
      client: client,
      userDID: appState.userDID,
      currentUserDID: appState.userDID
    )
    let profile = try AppBskyActorDefs.ProfileViewDetailed(
      did: DID(didString: appState.userDID),
      handle: Handle(handleString: "profile-render.test"),
      displayName: "Profile Render",
      description: nil,
      pronouns: nil,
      website: nil,
      avatar: nil,
      banner: nil,
      followersCount: 0,
      followsCount: 0,
      postsCount: 0,
      associated: nil,
      joinedViaStarterPack: nil,
      indexedAt: nil,
      createdAt: nil,
      viewer: nil,
      labels: nil,
      pinnedPost: nil,
      verification: nil,
      status: nil,
      debug: nil
    )

    let content = UnifiedProfileContentView(
      profile: profile,
      viewModel: viewModel,
      appState: appState,
      contentMaxWidth: 402,
      hasAttemptedLoadPosts: false,
      hasAttemptedLoadReplies: false,
      hasAttemptedLoadMedia: false,
      isEditingProfile: .constant(false),
      navigationPath: .constant(CatbirdNavigationPath()),
      refreshAllContent: {},
      onTabChange: { _ in },
      requestUnblock: {}
    )
    let controller = UIHostingController(rootView: content.environment(appState).environment(SceneNavigationContext(appState: appState, sceneID: UUID())))
    controller.loadViewIfNeeded()
    controller.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    controller.view.layoutIfNeeded()

    #expect(controller.view.bounds.size == CGSize(width: 402, height: 874))
  }

  @Test("Loaded profile content mounted in a live CatbirdHostingController window settles without hanging")
  func loadedProfileContentSettlesInLiveWindow() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:profile-window-test", client: client)
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer {
      sceneContext.invalidate()
      appState.cleanup()
    }
    let viewModel = ProfileViewModel(client: client, userDID: appState.userDID, currentUserDID: appState.userDID)
    let profile = try Self.makeProfile(
      did: appState.userDID, handle: "profile-window.test",
      displayName: "Profile Window", description: "Verifying profile list settles cleanly in a live window."
    )
    let content = UnifiedProfileContentView(
      profile: profile, viewModel: viewModel, appState: appState, contentMaxWidth: 402,
      hasAttemptedLoadPosts: true, hasAttemptedLoadReplies: false, hasAttemptedLoadMedia: false,
      isEditingProfile: .constant(false), navigationPath: .constant(CatbirdNavigationPath()),
      refreshAllContent: {}, onTabChange: { _ in }, requestUnblock: {}
    )
    let hosting = CatbirdHostingController(
      appState: appState, appStateManager: AppStateManager.isolatedForTesting(),
      sceneContext: sceneContext, shellEnvironment: CatbirdShellEnvironment(), rootView: content
    )
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    window.rootViewController = hosting
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }
    window.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(250))
    window.layoutIfNeeded()
    #expect(hosting.view.bounds.size == CGSize(width: 402, height: 874))
  }

  private static func makeProfile(
    did: String, handle: String, displayName: String, description: String?
  ) throws -> AppBskyActorDefs.ProfileViewDetailed {
    try AppBskyActorDefs.ProfileViewDetailed(
      did: DID(didString: did), handle: Handle(handleString: handle),
      displayName: displayName, description: description, pronouns: nil, website: nil,
      avatar: nil, banner: nil, followersCount: 12, followsCount: 8, postsCount: 3,
      associated: nil, joinedViaStarterPack: nil, indexedAt: nil, createdAt: nil,
      viewer: nil, labels: nil, pinnedPost: nil, verification: nil, status: nil, debug: nil
    )
  }

  @Test("Inline similar profiles bio and title normalization collapses blank lines and whitespace")
  func inlineSuggestedFollowsBioAndTitleNormalization() throws {
    #expect(InlineSuggestedFollowsCard.normalizedBio(nil) == nil)
    #expect(InlineSuggestedFollowsCard.normalizedBio("  \n\t  ") == nil)
    #expect(
      InlineSuggestedFollowsCard.normalizedBio("💛🤍💜🖤\n\n#1 Torment nexus engineer")
        == "💛🤍💜🖤 #1 Torment nexus engineer"
    )

    let named = AppBskyActorDefs.ProfileView(
      did: try DID(didString: "did:plc:named"),
      handle: try Handle(handleString: "named.test"),
      displayName: "  Eris  "
    )
    #expect(InlineSuggestedFollowsCard.displayTitle(for: named) == "Eris")

    let unnamed = AppBskyActorDefs.ProfileView(
      did: try DID(didString: "did:plc:unnamed"),
      handle: try Handle(handleString: "unnamed.test"),
      displayName: "   "
    )
    #expect(InlineSuggestedFollowsCard.displayTitle(for: unnamed) == "unnamed.test")

    let nilName = AppBskyActorDefs.ProfileView(
      did: try DID(didString: "did:plc:nilname"),
      handle: try Handle(handleString: "nilname.test"),
      displayName: nil
    )
    #expect(InlineSuggestedFollowsCard.displayTitle(for: nilName) == "nilname.test")
  }

  @Test("Inline similar profiles scroll view spans edge-to-edge of card container")
  func inlineSuggestedFollowsCardScrollsEdgeToEdge() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:similar-layout-test", client: client)
    let bios: [String?] = [
      "Line one\n\nLine two with extra detail",
      "Short bio",
      nil,
      "Another bio\nsecond line",
      "Fifth profile bio",
      nil
    ]
    let suggestions: [AppBskyActorDefs.ProfileView] = try bios.enumerated().map { idx, bio in
      AppBskyActorDefs.ProfileView(
        did: try DID(didString: "did:plc:similar-\(idx)"),
        handle: try Handle(handleString: "user\(idx).bsky.social"),
        displayName: "User \(idx)",
        description: bio
      )
    }

    let card = InlineSuggestedFollowsCard(
      actorHandle: "eriskii.net",
      suggestions: suggestions,
      path: .constant(CatbirdNavigationPath()),
      onSeeAll: {},
      onDismiss: {}
    )
    let controller = UIHostingController(
      rootView: card
        .environment(appState)
        .environment(SceneNavigationContext(appState: appState, sceneID: UUID()))
    )

    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 370, height: 320))
    window.rootViewController = controller
    window.makeKeyAndVisible()
    controller.view.frame = CGRect(x: 0, y: 0, width: 370, height: 320)
    controller.view.setNeedsLayout()
    controller.view.layoutIfNeeded()
    await Task.yield()
    controller.view.layoutIfNeeded()

    let scrollView = firstDescendant(ofType: UIScrollView.self, in: controller.view)
    let resolvedScrollView = try #require(scrollView)
    let scrollFrameInCard = resolvedScrollView.convert(resolvedScrollView.bounds, to: controller.view)

    #expect(abs(scrollFrameInCard.minX) <= 1.0)
    #expect(abs(scrollFrameInCard.width - controller.view.bounds.width) <= 1.0)
    #expect(resolvedScrollView.contentSize.width > scrollFrameInCard.width)
  }

  private func firstDescendant<T: UIView>(ofType type: T.Type, in view: UIView) -> T? {
    if let match = view as? T {
      return match
    }
    for subview in view.subviews {
      if let found = firstDescendant(ofType: type, in: subview) {
        return found
      }
    }
    return nil
  }
}
