#if os(iOS)
  import Petrel
  import PetrelCatbird
  import SwiftData
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  /// The controls of the two Circle pages, read from the real pages in a navigation bar.
  @MainActor
  @Suite("Circle page controls", .serialized, .timeLimit(.minutes(3)))
  struct CirclePageControlsTests {
    private let family = CircleTestFixtures.family
    private let work = CircleTestFixtures.work

    // MARK: - All Circles

    @Test("Feed and My Circles sit in the navigation bar and switch the page")
    func pickerInNavigationBar() async throws {
      let host = try await CirclePageHost(.overview, circles: [family, work])
      defer { host.close() }

      for title in ["Feed", "My Circles"] {
        let segment = try #require(await host.element { $0.label == title }, host.spoken)
        #expect(host.isInNavigationBar(segment), "\(title): \(segment.frame)")
      }
      #expect(host.now { $0.label?.contains("Owned by you") == true } == nil)

      let directory = try #require(host.now { $0.label == "My Circles" })
      #expect(directory.object.accessibilityActivate())
      #expect(await host.element { $0.label?.contains("Owned by you") == true } != nil, host.spoken)
    }

    @Test("The compose button floats above the bottom trailing edge, and the last row clears it")
    func composeButtonPlace() async throws {
      let host = try await CirclePageHost(.overview, circles: [family, work])
      defer { host.close() }

      try await expectFloatingComposeButton(in: host)
    }

    @Test("With one Circle, the compose button opens the composer for it")
    func composeInOnlyCircle() async throws {
      let host = try await CirclePageHost(.overview, circles: [family])
      defer { host.close() }

      let button = try #require(await host.composeButton(), host.spoken)
      #expect(button.label == "New Post in Family")
      #expect(button.object.accessibilityActivate())
      #expect(host.sceneContext.postComposerRequest?.destination == .circle(family))
    }

    @Test("With several Circles, the compose button asks which one")
    func composeAsksForCircle() async throws {
      let host = try await CirclePageHost(.overview, circles: [family, work])
      defer { host.close() }

      let button = try #require(await host.composeButton(), host.spoken)
      #expect(button.label == "New Circle Post")
      #expect(button.object.accessibilityHint == "Choose a Circle to compose a private post")
      _ = button.object.accessibilityActivate()
      try await Task.sleep(for: .milliseconds(200))
      #expect(host.sceneContext.postComposerRequest == nil)
    }

    @Test("Without a Circle there is nothing to post in")
    func noComposeButtonWithoutCircle() async throws {
      let host = try await CirclePageHost(.overview, circles: [])
      defer { host.close() }

      #expect(await host.element { $0.label == "Create a Circle" } != nil, host.spoken)
      #expect(host.now { $0.identifier == CirclePageHost.composeIdentifier } == nil)
    }

    @Test("Without a Circle, switching pages changes the words and moves nothing")
    func emptyPagesLineUp() async throws {
      let host = try await CirclePageHost(.overview, circles: [])
      defer { host.close() }

      let feed = try #require(await host.element { $0.label == "Nothing Shared Yet" }, host.spoken)
      let feedNotice = try #require(host.now { $0.label == "Private feed for close friends" }, host.spoken)

      let directory = try #require(host.now { $0.label == "My Circles" })
      #expect(directory.object.accessibilityActivate())
      let circles = try #require(await host.element { $0.label == "No Circles Yet" }, host.spoken)
      let circlesNotice = try #require(host.now { $0.label == "Private feed for close friends" }, host.spoken)

      #expect(circlesNotice.frame.minY.rounded() == feedNotice.frame.minY.rounded())
      #expect(circles.frame.minY.rounded() == feed.frame.minY.rounded())
    }

    @Test("An unfinished post for a Circle on the page is picked up again")
    func resumesCircleDraft() async throws {
      let host = try await CirclePageHost(.overview, circles: [family, work], unfinishedPost: .circle(work))
      defer { host.close() }

      let button = try #require(await host.composeButton(), host.spoken)
      #expect(button.label == "Resume draft")
      #expect(button.object.accessibilityActivate())
      #expect(host.sceneContext.postComposerRequest?.id == host.draftRequest.id)
    }

    @Test("An unfinished public post stays out of the Circles page")
    func leavesPublicDraftAlone() async throws {
      let host = try await CirclePageHost(.overview, circles: [family], unfinishedPost: .public)
      defer { host.close() }

      let button = try #require(await host.composeButton(), host.spoken)
      #expect(button.label == "New Post in Family")
      #expect(button.object.accessibilityActivate())
      #expect(host.sceneContext.postComposerRequest?.destination == .circle(family))
    }

    @Test("The plus sign creates a Circle, and offers a story once stories can be posted")
    func createControl() async throws {
      let plain = try await CirclePageHost(.overview, circles: [family])
      let create = await plain.element { $0.label == "Create Circle" }
      expectAtTrailingEdge(create, in: plain)
      plain.close()

      let withStories = try await CirclePageHost(.overview, circles: [StoryFixtures.circle], stories: true)
      defer { withStories.close() }
      let menu = await withStories.element { $0.label == "Create" }
      expectAtTrailingEdge(menu, in: withStories)
      #expect(withStories.now { $0.label == "Create Circle" } == nil)
    }

    // MARK: - One Circle

    @Test("A Circle’s own page has the floating compose button, and its bar keeps the actions menu")
    func circleComposeButtonPlace() async throws {
      let host = try await CirclePageHost(.circle(family), circles: [family, work])
      defer { host.close() }

      try await expectFloatingComposeButton(in: host)
      let actions = try #require(await host.element { $0.label == "Circle actions and settings" })
      #expect(host.isInNavigationBar(actions))
      #expect(host.now { host.isInNavigationBar($0) && $0.label == "New Post in Family" } == nil)
    }

    @Test("The compose button on a Circle’s own page posts there")
    func composeInThisCircle() async throws {
      let host = try await CirclePageHost(.circle(work), circles: [family, work], unfinishedPost: .circle(family))
      defer { host.close() }

      let button = try #require(await host.composeButton(), host.spoken)
      #expect(button.label == "New Post in Work")
      #expect(button.object.accessibilityActivate())
      #expect(host.sceneContext.postComposerRequest?.destination == .circle(work))
    }

    @Test("The composer grows out of the tapped button, also for an unfinished post", arguments: [false, true])
    func composerGrowsFromButton(unfinished: Bool) async throws {
      let host = try await CirclePageHost(
        .circle(family), circles: [family, work], unfinishedPost: unfinished ? .circle(family) : nil)
      defer { host.close() }

      let button = try #require(await host.composeButton(), host.spoken)
      #expect(button.object.accessibilityActivate())
      let request = try #require(host.sceneContext.postComposerRequest)
      let bridge = SceneComposerPresentationBridge.shared
      defer { bridge.clear(requestID: request.id) }
      #expect(bridge.usesZoomTransition(for: request.id))
      let source = try #require(bridge.zoomAnchor(for: request.id)?.view, "The button does not say where it is")
      #expect(source.convert(source.bounds, to: host.window) == button.frame)
    }

    @Test("The compose button casts the same shadow as Home’s")
    func composeButtonShadow() async throws {
      let circle = try await CirclePageHost(.circle(family), circles: [family])
      let button = await circle.composeButton()
      let shadows = circle.shadowRadii
      circle.close()

      let home = try await CirclePageHost(.homeButton, circles: [])
      defer { home.close() }
      let homeButton = await home.element { $0.identifier == "compose.fab" }

      try #require(button != nil && homeButton != nil)
      #expect(shadows == home.shadowRadii)
    }

    // MARK: - Shared expectations

    private func expectFloatingComposeButton(in host: CirclePageHost) async throws {
      let button = try #require(await host.composeButton(), host.spoken)
      let page = host.safeFrame
      #expect(abs(button.frame.width - FAB.circleSize) < 0.5, "\(button.frame)")
      #expect(abs(button.frame.height - FAB.circleSize) < 0.5, "\(button.frame)")
      #expect(abs(page.maxX - button.frame.maxX - FAB.edgeInset) < 0.5, "\(button.frame) in \(page)")
      #expect(abs(page.maxY - button.frame.maxY - FAB.edgeInset) < 0.5, "\(button.frame) in \(page)")

      let list = try #require(host.pageScrollView, "The page does not scroll")
      let room = list.adjustedContentInset.bottom - (host.window.bounds.maxY - page.maxY)
      #expect(room >= FAB.circleSize + FAB.edgeInset, "Only \(room) points below the last row")
    }

    private func expectAtTrailingEdge(_ element: AppAccessibility.Element?, in host: CirclePageHost) {
      guard let element else {
        Issue.record(host.spoken)
        return
      }
      #expect(host.isInNavigationBar(element), "\(element.frame)")
      #expect(element.frame.midX > host.window.bounds.maxX - 64, "\(element.frame)")
    }
  }

  /// A Circle page under a real navigation bar, loaded from scripted services.
  @MainActor
  private final class CirclePageHost {
    enum Page {
      case overview
      case circle(CircleSummary)
      /// Only Home’s compose button, to compare with.
      case homeButton
    }

    static let composeIdentifier = "circles.compose.fab"

    let sceneContext: SceneNavigationContext
    let window: UIWindow
    /// What the app opens when the page asks it for the waiting draft.
    let draftRequest = ScenePostComposerRequest()
    private let appState: AppState
    private let navigation: UINavigationController
    private let container: ModelContainer
    private let suiteName: String
    private let restoreAccessibility: @MainActor () -> Void

    init(
      _ page: Page, circles: [CircleSummary], stories: Bool = false, unfinishedPost: CircleDestination? = nil
    ) async throws {
      let account = CircleTestFixtures.alice.didString()
      let client = await ATProtoClient(baseURL: try #require(URL(string: "http://127.0.0.1:1")))
      appState = await writableTestAppState(userDID: account, client: client)
      appState.circleService = CircleService(transport: MockCircleTransport(circles: circles))
      appState.circleStoryService = StoryHarness(supportsStories: stories, account: account).service

      suiteName = "blue.catbird.tests.circle-page.\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suiteName))
      container = try ModelContainer(
        for: DraftPost.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
      let sceneID = UUID()
      let session = SceneComposerEditingSession(
        manager: ComposerDraftManager(accountDID: account, modelContext: container.mainContext, defaults: defaults),
        accountDID: account, sceneID: sceneID, defaults: defaults, persistDelay: .seconds(60))
      if let unfinishedPost {
        let claim = try session.beginNew(draft: Self.draft(for: unfinishedPost, account: account))
        try #require(session.minimize(claim: claim))
      }
      sceneContext = SceneNavigationContext(appState: appState, sceneID: sceneID, composerEditingSession: session)

      restoreAccessibility = AppAccessibility.enable()
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
      navigation = UINavigationController()

      let actions = MainComposeOverlayActions()
      let content = CirclePageUnderTest(page: page)
        .environment(AppStateManager.shared)
        .environment(sceneContext)
        .environment(\.mainComposeOverlayActions, actions)
        .applyAppStateEnvironment(appState)
      navigation.viewControllers = [UIHostingController(rootView: content)]
      window.rootViewController = navigation
      window.makeKeyAndVisible()
      actions.compose = { [sceneContext, draftRequest] in sceneContext.postComposerRequest = draftRequest }
    }

    func close() {
      window.isHidden = true
      window.rootViewController = nil
      restoreAccessibility()
      sceneContext.composerEditingSession.invalidate()
      UserDefaults.standard.removePersistentDomain(forName: suiteName)
      appState.cleanup()
    }

    private static func draft(for destination: CircleDestination, account: String) -> PostComposerDraft {
      var draft = PostComposerDraft(
        postText: "Half a thought", mediaItems: [], videoItem: nil, selectedGif: nil, selectedLanguages: [],
        selectedLabels: [], outlineTags: [], threadEntries: [], isThreadMode: false, currentThreadIndex: 0,
        parentPostURI: nil, quotedPostURI: nil)
      if case .circle(let circle) = destination {
        draft.circleDestination = CircleDraftDestination(circle: circle, accountDID: account, reply: nil)
      }
      return draft
    }

    /// The page without its bars.
    var safeFrame: CGRect {
      guard let page = navigation.topViewController?.view else { return .zero }
      return page.convert(page.safeAreaLayoutGuide.layoutFrame, to: window)
    }

    /// The scroll view that fills the page.
    var pageScrollView: UIScrollView? {
      func find(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.frame.height > window.bounds.height / 2 { return scroll }
        return view.subviews.lazy.compactMap { find(in: $0) }.first
      }
      return navigation.topViewController.flatMap { find(in: $0.view) }
    }

    /// The radius of every shadow drawn below the bar.
    var shadowRadii: [CGFloat] {
      func radii(in layer: CALayer) -> [CGFloat] {
        (layer.shadowOpacity > 0 ? [layer.shadowRadius] : []) + (layer.sublayers ?? []).flatMap { radii(in: $0) }
      }
      window.layoutIfNeeded()
      return navigation.topViewController.map { radii(in: $0.view.layer) } ?? []
    }

    func isInNavigationBar(_ element: AppAccessibility.Element) -> Bool {
      navigation.navigationBar.convert(navigation.navigationBar.bounds, to: window)
        .contains(CGPoint(x: element.frame.midX, y: element.frame.midY))
    }

    /// What VoiceOver reaches in the bar and on the page, with frames in the window.
    private var elements: [AppAccessibility.Element] {
      window.layoutIfNeeded()
      let roots = [navigation.navigationBar, navigation.topViewController?.view].compactMap { $0 }
      return roots.flatMap { root in
        AppAccessibility.elements(in: root).map {
          AppAccessibility.Element(
            identifier: $0.identifier, label: $0.label, traits: $0.traits, frame: root.convert($0.frame, to: window),
            object: $0.object)
        }
      }
    }

    /// Everything on the screen in words, for a failed expectation.
    var spoken: Comment {
      "The screen shows: \(elements.map { $0.label ?? $0.identifier ?? "?" })"
    }

    func now(where matches: (AppAccessibility.Element) -> Bool) -> AppAccessibility.Element? {
      elements.first(where: matches)
    }

    /// The first matching element, waiting for the page to load.
    func element(where matches: (AppAccessibility.Element) -> Bool) async -> AppAccessibility.Element? {
      let deadline = ContinuousClock.now + .seconds(10)
      while ContinuousClock.now < deadline {
        if let found = now(where: matches) { return found }
        try? await Task.sleep(for: .milliseconds(50))
      }
      return nil
    }

    func composeButton() async -> AppAccessibility.Element? {
      await element { $0.identifier == Self.composeIdentifier }
    }
  }

  private struct CirclePageUnderTest: View {
    let page: CirclePageHost.Page
    @State private var path = CatbirdNavigationPath()

    var body: some View {
      switch page {
      case .overview:
        CirclesFeedView(path: $path)
      case .circle(let circle):
        CircleDetailView(circle: circle, path: $path)
      case .homeButton:
        MainComposeOverlayView(embedsInUIKitHost: true)
      }
    }
  }
#endif
