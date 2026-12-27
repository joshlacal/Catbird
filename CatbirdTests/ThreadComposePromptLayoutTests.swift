#if os(iOS)
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("Thread compose prompt layout", .serialized)
  @MainActor
  struct ThreadComposePromptLayoutTests {
    @Test("Quick reply host uses its intrinsic content height")
    func quickReplyHostUsesIntrinsicContentHeight() {
      let hostingController = ThreadViewController.makeComposePromptHostingController(
        rootView: AnyView(Text("Write your reply"))
      )

      #expect(hostingController.sizingOptions.contains(.intrinsicContentSize))
      #expect(hostingController.view.contentHuggingPriority(for: .vertical) == .required)
      #expect(hostingController.view.contentCompressionResistancePriority(for: .vertical) == .required)
      #expect(hostingController.safeAreaRegions.isEmpty)
    }

    @Test("Prompt is pinned directly to the view keyboardLayoutGuide top with bottom safe area")
    func promptPinsToSafeAreaLayoutGuideBottom() async throws {
      let (window, parent) = try self.makeWindowedParent()
      defer { window.isHidden = true }
      parent.additionalSafeAreaInsets.bottom = 83
      let view = try #require(parent.view)
      let container = UIView()
      container.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(container)
      let constraint = ThreadViewController.makeComposePromptBottomConstraint(container: container, in: view)
      NSLayoutConstraint.activate([
        constraint,
        container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        container.widthAnchor.constraint(equalToConstant: ControlHeight.minHitTarget),
        container.heightAnchor.constraint(equalToConstant: ControlHeight.minHitTarget)
      ])
      await self.settleLayout(in: parent, iterations: 6)
      expectPromptRestsOnSafeArea(container, in: view)
      #expect(constraint.firstItem === container)
      #expect(constraint.firstAttribute == .bottom)
      #expect(constraint.secondItem === view.keyboardLayoutGuide)
      #expect(constraint.secondAttribute == .top)
      #expect(constraint.relation == .equal)
    }

    @Test("ThreadViewController pushed directly onto UIKit shell registers scrollView, edge interaction, and chrome")
    func threadControllerRegistersScrollViewPinsSafeAreaPromptAndConfiguresNavigationChrome() async throws {
      let (appState, sceneContext) = await self.makeAllowedAppState(didPrefix: "thread-shell")
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let shell = CatbirdRootShellViewController(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment()
      )
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      window.rootViewController = shell
      window.makeKeyAndVisible()
      defer { window.isHidden = true }

      shell.view.frame = window.bounds
      shell.view.layoutIfNeeded()

      let postURI = try ATProtocolURI(uriString: "at://did:plc:threadmaker/app.bsky.feed.post/3abc123")
      let navController = shell.mainTabBarController.homeSplitController.primaryNavigationController
      navController.apply(routes: [.destination(.post(postURI))], animated: false)
      shell.view.layoutIfNeeded()

      let container = try #require(navController.topViewController as? AgeProtectedContainerViewController)
      let threadVC = try #require(container.unwrappedContentController as? ThreadViewController)
      threadVC.view.layoutIfNeeded()

      try self.assertThreadShellChromeAndPrompt(container: container, threadVC: threadVC)
      try self.assertCircleThreadChrome(
        appState: appState, navController: navController, shell: shell, postURI: postURI
      )
    }

    @Test("Reply content resists a full-screen vertical proposal and still wraps")
    func promptKeepsNaturalHeight() {
      let host = ThreadViewController.makeComposePromptHostingController(
        rootView: AnyView(
          Text("Write your reply with enough text to wrap at a narrow width")
            .appFont(AppTextRole.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.lg)
        )
      )
      let wide = host.sizeThatFits(in: CGSize(width: 390, height: 800))
      let narrow = host.sizeThatFits(in: CGSize(width: 180, height: 800))
      #expect(wide.height < 200)
      #expect(narrow.height > wide.height)
      #expect(narrow.height < 400)
    }

    @Test("Prompt stays on the safeAreaLayoutGuide bottom when bottom safe area grows")
    func promptIgnoresBottomSafeAreaGrowth() async throws {
      let (window, parent) = try self.makeWindowedParent()
      defer { window.isHidden = true }

      let host = self.installPinnedComposePrompt(in: parent)
      await self.settleLayout(in: parent, iterations: 6)
      let restingHeight = host.view.frame.height
      #expect(restingHeight > 0 && restingHeight < 120)

      for bottom in [CGFloat(49), 100, 0, 100] {
        parent.additionalSafeAreaInsets.bottom = bottom
        parent.view.layoutIfNeeded()
        #expect(
          abs(host.view.frame.height - restingHeight) < 0.5,
          "bottom=\(bottom) first-pass height \(host.view.frame.height) vs \(restingHeight)")
        await self.settleLayout(in: parent, iterations: 6)
        let safeBottom = parent.view.safeAreaLayoutGuide.layoutFrame.maxY
        let hostBottom = host.view.convert(host.view.bounds, to: parent.view).maxY
        #expect(
          abs(host.view.frame.height - restingHeight) < 0.5,
          "bottom=\(bottom) settled height \(host.view.frame.height) vs \(restingHeight)")
        #expect(abs(hostBottom - safeBottom) < 0.5)
      }
    }

    @Test("Prompt height does not depend on overlapping the bottom safe area")
    func promptHeightIgnoresSafeAreaOverlap() async throws {
      let scene = try #require(
        UIApplication.shared.connectedScenes
          .compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
      let parent = UIViewController()
      parent.additionalSafeAreaInsets.bottom = 83
      window.rootViewController = parent
      window.isHidden = false
      defer { window.isHidden = true }

      let host = ThreadViewController.makeComposePromptHostingController(
        rootView: AnyView(
          Text("Write your reply").padding(.vertical, Space.sm).frame(minHeight: ControlHeight.minHitTarget)
            .frame(maxWidth: .infinity).padding(.vertical, Space.sm))
      )
      host.view.translatesAutoresizingMaskIntoConstraints = false
      parent.addChild(host)
      parent.view.addSubview(host.view)
      let clear = host.view.bottomAnchor.constraint(equalTo: parent.view.safeAreaLayoutGuide.bottomAnchor)
      let overlapping = host.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor)
      NSLayoutConstraint.activate([
        host.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
        host.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor),
        clear
      ])
      host.didMove(toParent: parent)

      func settle() async {
        for _ in 0..<4 {
          parent.view.layoutIfNeeded()
          try? await Task.sleep(for: .milliseconds(16))
        }
      }
      await settle()
      let natural = host.view.frame.height

      clear.isActive = false
      overlapping.isActive = true
      await settle()
      #expect(
        abs(host.view.frame.height - natural) < 0.5,
        "overlapping host grew from \(natural) to \(host.view.frame.height)")

      overlapping.isActive = false
      clear.isActive = true
      await settle()
      #expect(abs(host.view.frame.height - natural) < 0.5)
    }

    @Test("Inline reply drafts persist across navigation per account and post URI")
    func inlineReplyDraftStorePersistsAndClears() {
      let postA = "at://did:plc:author/app.bsky.feed.post/draft-test-a"
      let postB = "at://did:plc:author/app.bsky.feed.post/draft-test-b"
      let account1 = "did:plc:viewer1"
      let account2 = "did:plc:viewer2"
      defer {
        ThreadInlineReplyDraftStore.clearDraft(for: postA, accountDID: account1)
        ThreadInlineReplyDraftStore.clearDraft(for: postA, accountDID: account2)
        ThreadInlineReplyDraftStore.clearDraft(for: postB, accountDID: account1)
      }

      ThreadInlineReplyDraftStore.setDraft("Hello @alice.bsky.social", for: postA, accountDID: account1)
      #expect(ThreadInlineReplyDraftStore.draft(for: postA, accountDID: account1) == "Hello @alice.bsky.social")
      #expect(ThreadInlineReplyDraftStore.draft(for: postA, accountDID: account2).isEmpty)
      #expect(ThreadInlineReplyDraftStore.draft(for: postB, accountDID: account1).isEmpty)

      ThreadInlineReplyDraftStore.setDraft("   \n ", for: postA, accountDID: account1)
      #expect(ThreadInlineReplyDraftStore.draft(for: postA, accountDID: account1).isEmpty)
    }
  }

  extension ThreadComposePromptLayoutTests {
    private func makeAllowedAppState(didPrefix: String) async -> (AppState, SceneNavigationContext) {
      let checker = AgeAccessControlledChecker()
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(
        userDID: "did:plc:\(didPrefix)-\(UUID().uuidString.lowercased())",
        client: client,
        regulatoryChecker: checker
      )
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      let initialRefresh = await ageAccessJoinedRefresh(appState.ageAccess)
      await checker.waitForCalls(1)
      await checker.resolve(
        1,
        with: PlatformAgeSignal(
          requirement: .ageCheckRequired,
          ageBand: .adult,
          significantChangeConsentRequired: false
        )
      )
      await initialRefresh.value
      return (appState, sceneContext)
    }

    private func assertThreadShellChromeAndPrompt(
      container: AgeProtectedContainerViewController,
      threadVC: ThreadViewController
    ) throws {
      #expect(container.contentScrollView(for: .bottom) === threadVC.threadCollectionView)
      #expect(threadVC.contentScrollView(for: .bottom) === threadVC.threadCollectionView)

      let hasKeyboardGuideBottomConstraint = threadVC.view.constraints.contains { constraint in
        (constraint.firstItem === threadVC.threadComposePromptContainer
          && constraint.firstAttribute == .bottom
          && constraint.secondItem === threadVC.view.keyboardLayoutGuide
          && constraint.secondAttribute == .top)
          || (constraint.secondItem === threadVC.threadComposePromptContainer
            && constraint.secondAttribute == .bottom
            && constraint.firstItem === threadVC.view.keyboardLayoutGuide
            && constraint.firstAttribute == .top)
      }
      threadVC.additionalSafeAreaInsets.bottom = 83
      threadVC.view.layoutIfNeeded()
      expectPromptRestsOnSafeArea(threadVC.threadComposePromptContainer, in: threadVC.view)
      #expect(hasKeyboardGuideBottomConstraint)

      if #available(iOS 26.0, *) {
        let interaction = threadVC.threadComposePromptContainer.interactions
          .compactMap { $0 as? UIScrollEdgeElementContainerInteraction }
          .first
        #expect(interaction != nil)
        #expect(interaction?.edge == .bottom)
        #expect(interaction?.scrollView === threadVC.threadCollectionView)
      }

      #expect(container.navigationItem.largeTitleDisplayMode == .never)
      #expect(container.navigationItem.title == "Post")
      let menu = try #require(container.navigationItem.rightBarButtonItem?.menu)
      let childTitles = menu.children.flatMap { element -> [String] in
        if let submenu = element as? UIMenu {
          return submenu.children.map(\.title)
        }
        return [element.title]
      }
      #expect(childTitles.contains("Top"))
      #expect(childTitles.contains("Latest"))
      #expect(childTitles.contains("Oldest"))
      #expect(childTitles.contains("Linear"))
      #expect(childTitles.contains("Threaded"))
    }

    private func assertCircleThreadChrome(
      appState: AppState,
      navController: CatbirdNavigationController,
      shell: CatbirdRootShellViewController,
      postURI: ATProtocolURI
    ) throws {
      appState.circleCapability = .supported
      let circle = CircleSummary(
        uri: try SpaceRef(uriString: "at:space/did:plc:threadmaker/blue.catbird.circle/3circle"),
        circleId: try TID(tidString: "3l7familycirc"),
        name: "Close Friends",
        owner: try DID(didString: "did:plc:threadmaker"),
        memberCount: 2,
        muted: false,
        latestKeyVersion: nil
      )
      navController.apply(routes: [.destination(.circlePost(postURI, circle))], animated: false)
      shell.view.layoutIfNeeded()
      let circleContainer = try #require(navController.topViewController as? AgeProtectedContainerViewController)
      let circleThreadVC = try #require(circleContainer.unwrappedContentController as? ThreadViewController)
      #expect(circleContainer.navigationItem.title == "Close Friends")
      #expect(circleContainer.navigationItem.largeTitleDisplayMode == .never)
      #expect(circleThreadVC.contentScrollView(for: .bottom) === circleThreadVC.threadCollectionView)
    }

    private func makeWindowedParent() throws -> (UIWindow, UIViewController) {
      let scene = try #require(
        UIApplication.shared.connectedScenes
          .compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
      let parent = UIViewController()
      window.rootViewController = parent
      window.isHidden = false
      return (window, parent)
    }

    private func installPinnedComposePrompt(in parent: UIViewController) -> UIHostingController<AnyView> {
      let container = UIView()
      container.translatesAutoresizingMaskIntoConstraints = false
      parent.view.addSubview(container)
      let bottomConstraint = ThreadViewController.makeComposePromptBottomConstraint(
        container: container, in: parent.view)
      let host = ThreadViewController.makeComposePromptHostingController(
        rootView: AnyView(
          Text("Write your reply")
            .padding(.vertical, Space.sm)
            .frame(minHeight: ControlHeight.minHitTarget)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.sm)
        )
      )
      host.view.translatesAutoresizingMaskIntoConstraints = false
      host.view.backgroundColor = .clear
      parent.addChild(host)
      container.addSubview(host.view)
      NSLayoutConstraint.activate([
        container.leadingAnchor.constraint(equalTo: parent.view.safeAreaLayoutGuide.leadingAnchor),
        container.trailingAnchor.constraint(equalTo: parent.view.safeAreaLayoutGuide.trailingAnchor),
        bottomConstraint,
        host.view.topAnchor.constraint(equalTo: container.topAnchor),
        host.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        host.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        host.view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
      ])
      host.didMove(toParent: parent)
      return host
    }

    /// The prompt's bottom edge sits on the safe area, clear of the home indicator.
    private func expectPromptRestsOnSafeArea(_ prompt: UIView, in view: UIView) {
      let safeBottom = view.safeAreaLayoutGuide.layoutFrame.maxY
      #expect(safeBottom < view.bounds.maxY)
      #expect(abs(prompt.frame.maxY - safeBottom) < 0.5, "prompt \(prompt.frame.maxY) vs safe area \(safeBottom)")
    }

    private func settleLayout(in parent: UIViewController, iterations: Int) async {
      for _ in 0..<iterations {
        parent.view.setNeedsLayout()
        parent.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(16))
      }
    }
  }
#endif
