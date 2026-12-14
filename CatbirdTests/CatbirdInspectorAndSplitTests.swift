#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("CatbirdInspectorAndSplit", .serialized)
  @MainActor
  struct CatbirdInspectorAndSplitTests {
    private func makeURI(_ rkey: String) throws -> ATProtocolURI {
      try ATProtocolURI(uriString: "at://did:plc:inspector12345/app.bsky.feed.post/\(rkey)")
    }

    private func makeCircle(name: String = "Test Circle") throws -> CircleSummary {
      CircleSummary(
        uri: try SpaceRef(uriString: "at:space/did:plc:inspector12345/blue.catbird.circle/3abc"),
        circleId: try TID(tidString: "3l7familycirc"),
        name: name,
        owner: try DID(didString: "did:plc:inspector12345"),
        memberCount: 3,
        muted: false,
        latestKeyVersion: nil
      )
    }

    @Test func usesInspectorEvaluatesAgainstFullShellWidthWithoutBounceOn834ptIPadPortrait() {
      let iPadPortraitWidth: CGFloat = 834

      #expect(
        CatbirdInspectorColumnController.usesInspector(horizontalSizeClass: .regular, fullShellWidth: iPadPortraitWidth)
      )

      let postInspectorMainWidth = iPadPortraitWidth - CatbirdInspectorColumnController.idealWidth
      #expect(postInspectorMainWidth == 454)
      #expect(
        CatbirdInspectorColumnController.usesInspector(horizontalSizeClass: .regular, fullShellWidth: iPadPortraitWidth)
      )

      #expect(
        !CatbirdInspectorColumnController.usesInspector(
          horizontalSizeClass: .compact, fullShellWidth: iPadPortraitWidth))
      #expect(!CatbirdInspectorColumnController.usesInspector(horizontalSizeClass: .regular, fullShellWidth: 799))
      #expect(!CatbirdInspectorColumnController.usesInspector(horizontalSizeClass: .regular, fullShellWidth: .nan))

      #expect(CatbirdInspectorColumnController.clampedWidth(200) == 340)
      #expect(CatbirdInspectorColumnController.clampedWidth(380) == 380)
      #expect(CatbirdInspectorColumnController.clampedWidth(600) == 480)
      #expect(CatbirdInspectorColumnController.clampedWidth(.nan) == 380)
    }

    @Test func openingAndClosingInspectorNarrowsAndRestoresSplitWithoutRecreatingDetailVC() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(userDID: "did:plc:inspectorsplit-\(UUID().uuidString.lowercased())", client: client)
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }
      await self.verifySplitInspectorLifecycle(appState: appState, sceneContext: sceneContext)
    }

    @Test func destinationFactoryResolvesEveryCatbirdRouteAndAgeGatesNonSettingsRoutes() async throws {
      let checker = AgeAccessControlledChecker()
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(
        userDID: "did:plc:factory-\(UUID().uuidString.lowercased())",
        client: client,
        regulatoryChecker: checker
      )
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }
      try await self.verifyDestinationFactory(appState: appState, sceneContext: sceneContext, checker: checker)
    }
  }

  extension CatbirdInspectorAndSplitTests {
    fileprivate func verifySplitInspectorLifecycle(appState: AppState, sceneContext: SceneNavigationContext) async {
      let shellEnvironment = CatbirdShellEnvironment()
      let primaryRoot = UIViewController()
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(),
        primaryRootViewController: primaryRoot,
        shellEnvironment: shellEnvironment,
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { _ in }
      )
      let shellWidth: CGFloat = 834
      let shellHeight: CGFloat = 1210
      split.traitOverrides.horizontalSizeClass = .regular
      split.view.frame = CGRect(x: 0, y: 0, width: shellWidth, height: shellHeight)
      split.view.layoutIfNeeded()

      split.apply(routes: [.destination(.profile("did:plc:alice"))], animated: false)
      split.view.layoutIfNeeded()
      #expect(split.isSplitActive && split.showsDetailPane)
      guard let pushedVC = split.detailNavigationController?.viewControllers.dropFirst().first else {
        Issue.record("Expected pushed detail VC before opening inspector")
        return
      }

      self.assertInspectorToggleOnSplit(
        split: split, appState: appState, sceneContext: sceneContext,
        shellEnvironment: shellEnvironment, pushedVC: pushedVC
      )
    }

    fileprivate func assertInspectorToggleOnSplit(
      split: CatbirdAdaptiveSplitController, appState: AppState, sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment, pushedVC: UIViewController
    ) {
      let primaryRoot = split.primaryNavigationController.viewControllers[0]
      let shellWidth: CGFloat = 834
      let shellHeight: CGFloat = 1210
      var closeCount = 0
      let request = SceneCopilotRequest(context: .general)
      let inspector = CatbirdInspectorColumnController(
        appState: appState, appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext, shellEnvironment: shellEnvironment,
        initialRequest: request, onCloseInspector: { closeCount += 1 }
      )
      #expect(inspector.columnWidth == CatbirdInspectorColumnController.idealWidth)
      #expect(inspector.currentRequest?.id == request.id)
      inspector.view.frame = CGRect(
        x: shellWidth - inspector.columnWidth, y: 0, width: inspector.columnWidth, height: shellHeight)
      inspector.view.layoutIfNeeded()
      #expect(inspector.separatorView.superview === inspector.view && inspector.separatorView.frame.width > 0)

      let narrowedWidth = shellWidth - inspector.columnWidth
      #expect(narrowedWidth == 454)
      #expect(CatbirdInspectorColumnController.usesInspector(horizontalSizeClass: .regular, fullShellWidth: shellWidth))
      split.view.frame = CGRect(x: 0, y: 0, width: narrowedWidth, height: shellHeight)
      split.view.layoutIfNeeded()
      #expect(!split.isSplitActive && !split.showsDetailPane)
      #expect(
        split.primaryNavigationController.viewControllers.count == 2
          && split.primaryNavigationController.viewControllers[1] === pushedVC)

      inspector.triggerClose()
      #expect(closeCount == 1)
      split.view.frame = CGRect(x: 0, y: 0, width: shellWidth, height: shellHeight)
      split.view.layoutIfNeeded()
      #expect(
        split.isSplitActive && split.showsDetailPane
          && split.primaryNavigationController.viewControllers == [primaryRoot])
      #expect(
        split.detailNavigationController?.viewControllers.count == 2
          && split.detailNavigationController?.viewControllers[1] === pushedVC)

      let nextRequest = SceneCopilotRequest(context: .general, initialPrompt: "Follow-up")
      inspector.update(request: nextRequest)
      #expect(inspector.currentRequest?.id == nextRequest.id)
      inspector.update(request: nil)
      #expect(inspector.currentRequest == nil)
    }

    fileprivate func verifyDestinationFactory(
      appState: AppState,
      sceneContext: SceneNavigationContext,
      checker: AgeAccessControlledChecker
    ) async throws {
      let initialRefresh = await ageAccessJoinedRefresh(appState.ageAccess)
      await checker.waitForCalls(1)
      #expect(!appState.ageAccess.allows(.generalContent))
      #expect(!appState.ageAccess.allows(.directMessaging))

      var routedSettings: [SettingsRoute] = []
      let factory = CatbirdDestinationViewControllerFactory(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment(),
        onSettingsRoute: { routedSettings.append($0) }
      )
      var path = CatbirdNavigationPath()
      let pathBinding = Binding(get: { path }, set: { path = $0 })
      let postURI = try self.makeURI("post-1")
      let ageGatedRoutes = try self.makeAgeGatedRoutes(postURI: postURI)

      for route in ageGatedRoutes {
        let controller = factory.makeViewController(for: route, pathBinding: pathBinding)
        guard let gatedContainer = controller as? AgeProtectedContainerViewController else {
          Issue.record("Expected AgeProtectedContainerViewController for \(route)")
          continue
        }
        _ = gatedContainer.view
        #expect(gatedContainer.activeContentController == nil)
        #expect(gatedContainer.children.first is CatbirdHostingController<PlatformAgeProtectedContent<EmptyView>>)
        if case .destination(.conversation) = route { #expect(gatedContainer.hidesBottomBarWhenPushed) }
        if case .destination(.mlsConversation) = route { #expect(gatedContainer.hidesBottomBarWhenPushed) }
      }

      let settingsController = factory.makeViewController(
        for: .destination(.settings(.appearance)), pathBinding: pathBinding)
      #expect(!(settingsController is AgeProtectedContainerViewController))
      #expect(routedSettings == [.appearance])
      self.assertRestrictionMapping(postURI: postURI)

      let bookmarksContainer =
        factory.makeViewController(
          for: .destination(.bookmarks),
          pathBinding: pathBinding
        ) as? AgeProtectedContainerViewController
      _ = bookmarksContainer?.view
      #expect(bookmarksContainer?.activeContentController == nil)

      await checker.resolve(
        1,
        with: PlatformAgeSignal(
          requirement: .ageCheckRequired, ageBand: .adult, significantChangeConsentRequired: false)
      )
      await initialRefresh.value
      for _ in 0..<20 where bookmarksContainer?.activeContentController == nil { await Task.yield() }
      #expect(bookmarksContainer?.activeContentController != nil)
    }

    fileprivate func makeAgeGatedRoutes(postURI: ATProtocolURI) throws -> [CatbirdRoute] {
      let feedURI = try self.makeURI("feed-1")
      let listURI = try self.makeURI("list-1")
      let packURI = try self.makeURI("pack-1")
      let circle = try self.makeCircle()
      let author = try DID(didString: "did:plc:inspector12345")
      let samplePost = PublicPostTestFixtures.makePostView(uri: postURI, authorDID: author, text: "Video")
      let zoomSource = VideoFeedZoomSource(
        sectionID: UUID(), postURI: postURI.uriString(), namespace: Namespace().wrappedValue)
      return [
        .destination(.profile("did:plc:alice")),
        .destination(.post(postURI)),
        .destination(.hashtag("swift")),
        .destination(.topic("ios")),
        .destination(.timeline),
        .destination(.feed(feedURI)),
        .destination(.list(listURI)),
        .destination(.createList),
        .destination(.editList(listURI)),
        .destination(.listManager),
        .destination(.listDiscovery),
        .destination(.listFeed(listURI)),
        .destination(.listMembers(listURI)),
        .destination(.starterPack(packURI)),
        .destination(.starterPackShort("abc123")),
        .destination(.postLikes(postURI.uriString())),
        .destination(.postReposts(postURI.uriString())),
        .destination(.postQuotes(postURI.uriString())),
        .destination(.bookmarks),
        .destination(.activitySubscriptions),
        .destination(.circlePost(postURI, circle)),
        .destination(.circlesFeed),
        .destination(.circleDetail(circle)),
        .destination(.notificationActivity([postURI])),
        .destination(.videoFeed),
        .destination(.videoFeedStartingAt(NavigationPostIdentity(samplePost))),
        .destination(.videoFeedZoom(NavigationPostIdentity(samplePost), source: zoomSource)),
        .destination(.conversation("convo-1")),
        .destination(.mlsConversation("mls-1")),
        .destination(.chatTab),
        .profile(.section(.likes, did: "did:plc:alice", viewModel: nil)),
        .profile(.followers("did:plc:alice")),
        .profile(.following("did:plc:alice")),
        .profile(.knownFollowers("did:plc:alice"))
      ]
    }

    fileprivate func assertRestrictionMapping(postURI: ATProtocolURI) {
      #expect(
        CatbirdDestinationViewControllerFactory.ageRestriction(for: .destination(.conversation("c1")))?.operation
          == .directMessaging)
      #expect(
        CatbirdDestinationViewControllerFactory.ageRestriction(for: .destination(.mlsConversation("m1")))?.operation
          == .directMessaging)
      #expect(
        CatbirdDestinationViewControllerFactory.ageRestriction(for: .destination(.chatTab))?.operation
          == .directMessaging)
      #expect(
        CatbirdDestinationViewControllerFactory.ageRestriction(for: .destination(.bookmarks))?.operation
          == .generalContent)
      #expect(
        CatbirdDestinationViewControllerFactory.ageRestriction(for: .destination(.post(postURI)))?.safetyTarget
          == postURI.uriString())
      #expect(CatbirdDestinationViewControllerFactory.ageRestriction(for: .destination(.settings(.home))) == nil)
    }
  }
#endif
