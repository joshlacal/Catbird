#if os(iOS)
import Observation
import Petrel
import SwiftUI
import Testing
import UIKit
import XCTest
@testable import Catbird

/// Real SwiftUI footer overlay plus the production transcript collection.
/// Keyboard reservation is controlled locally; no account or software keyboard
/// preference is required to exercise viewport growth and shrink deterministically.
@MainActor
final class ChatViewportIntegrationTests: XCTestCase {
  private struct NoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal { .none }
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  }

  @MainActor @Observable
  final class State {
    var footerHeight: CGFloat = 52
    var keyboardHeight: CGFloat = 0
    @ObservationIgnored var footerFrame = CGRect.zero
  }

  final class TranscriptController: UIViewController {
    let collection = ChatTranscriptCollectionView(frame: .zero, collectionViewLayout: ChatAnchoredLayout())
    var source: UICollectionViewDiffableDataSource<Int, Int>!
    let messageCount: Int

    init(messageCount: Int = 50) {
      self.messageCount = messageCount
      super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
      super.viewDidLoad()
      collection.frame = view.bounds
      collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.addSubview(collection)
      let registration = UICollectionView.CellRegistration<ChatTranscriptCell, Int> { cell, _, id in
        cell.contentConfiguration = UIHostingConfiguration {
          ChatTranscriptContent(cell: cell) {
            Text("Message \(id)").frame(maxWidth: .infinity, minHeight: 64)
          }
        }.margins(.all, 0)
      }
      source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, index, id in
        collection.dequeueConfiguredReusableCell(using: registration, for: index, item: id)
      }
      var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
      snapshot.appendSections([0])
      snapshot.appendItems(Array(0..<messageCount))
      source.apply(snapshot, animatingDifferences: false)
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      collection.layoutIfNeeded()
    }
  }

  struct Bridge: UIViewControllerRepresentable {
    let controller: TranscriptController
    @Environment(\.chatTranscriptBottomInset) private var bottomInset
    func makeUIViewController(context: Context) -> TranscriptController { controller }
    func updateUIViewController(_ controller: TranscriptController, context: Context) {
      controller.collection.contentInset.bottom = bottomInset
      controller.collection.verticalScrollIndicatorInsets.bottom = bottomInset
    }
  }

  struct Screen: View {
    let state: State
    let controller: TranscriptController
    var body: some View {
      NavigationStack {
        Bridge(controller: controller)
          .chatTranscriptViewport {
            Color.clear.frame(height: state.footerHeight)
              .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.footerFrame = $0 }
          }
          .navigationTitle("Chat")
          .toolbarTitleDisplayMode(.inline)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        Color.clear.frame(height: state.keyboardHeight)
      }
    }
  }

  @MainActor
  final class Fixture {
    let state = State()
    let controller: TranscriptController
    let window: UIWindow
    let host: UIHostingController<Screen>

    init(messageCount: Int = 50) throws {
      controller = TranscriptController(messageCount: messageCount)
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
      host = UIHostingController(rootView: Screen(state: state, controller: controller))
      window.rootViewController = host
      window.isHidden = false
    }

    var collection: UICollectionView { controller.collection }
    var bottom: CGFloat { max(-collection.adjustedContentInset.top,
      collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom) }
    func settle() async throws {
      for _ in 0..<8 {
        try await Task.sleep(for: .milliseconds(20))
        host.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        collection.layoutIfNeeded()
      }
    }
    func pinBottom() {
      let layout = collection.collectionViewLayout as! ChatAnchoredLayout
      layout.preservesSelfSizingAnchor = false
      for _ in 0..<3 {
        collection.contentOffset.y = bottom
        collection.layoutIfNeeded()
      }
      layout.preservesSelfSizingAnchor = true
      collection.layoutIfNeeded()
    }
    func readerAnchor() throws -> ChatVisibleItemAnchor<Int> {
      try XCTUnwrap(ChatVisibleItemAnchor.capture(in: collection,
        itemAt: { self.controller.source.itemIdentifier(for: $0) }, include: { _ in true }))
    }
    func viewportY(_ id: Int) throws -> CGFloat {
      let index = try XCTUnwrap(controller.source.indexPath(for: id))
      return try XCTUnwrap(collection.layoutAttributesForItem(at: index)).frame.minY - collection.contentOffset.y
    }
  }

  func testShortTranscriptCrossesViewportBoundaryWithoutDuplicateBottomSpace() async throws {
    for count in [0, 3] {
      let fixture = try Fixture(messageCount: count)
      try await fixture.settle()
      fixture.pinBottom()
      fixture.state.keyboardHeight = 500
      fixture.state.footerHeight = 100
      try await fixture.settle()
      XCTAssertEqual(fixture.collection.contentOffset.y, fixture.bottom, accuracy: 2)
      XCTAssertEqual(fixture.collection.adjustedContentInset.bottom, fixture.state.footerHeight, accuracy: 2)
      fixture.state.keyboardHeight = 0
      fixture.state.footerHeight = 52
      try await fixture.settle()
      XCTAssertEqual(fixture.collection.contentOffset.y, fixture.bottom, accuracy: 2)
      fixture.window.isHidden = true
    }
  }

  func testComposerHeightConsumesViewportExactlyOnce() async throws {
    let fixture = try Fixture()
    defer { fixture.window.isHidden = true }
    try await fixture.settle()
    let originalHeight = fixture.collection.bounds.height
    fixture.state.footerHeight += 120
    try await fixture.settle()
    XCTAssertEqual(fixture.collection.bounds.height, originalHeight, accuracy: 2)
    XCTAssertEqual(fixture.collection.contentInset.bottom, fixture.state.footerHeight, accuracy: 2)
    XCTAssertEqual(fixture.collection.adjustedContentInset.bottom, fixture.state.footerHeight, accuracy: 2)
    XCTAssertEqual(fixture.collection.contentInsetAdjustmentBehavior, .never)
    let frame = fixture.collection.convert(fixture.collection.bounds, to: fixture.window)
    XCTAssertEqual(frame.maxY, fixture.state.footerFrame.maxY, accuracy: 2)
    XCTAssertEqual(frame.maxY - fixture.collection.adjustedContentInset.bottom,
      fixture.state.footerFrame.minY, accuracy: 2)
  }

  func testBottomIntentSurvivesComposerAndKeyboardReservationChanges() async throws {
    let fixture = try Fixture()
    defer { fixture.window.isHidden = true }
    try await fixture.settle()
    fixture.pinBottom()
    fixture.state.footerHeight = 190
    fixture.state.keyboardHeight = 260
    try await fixture.settle()
    XCTAssertEqual(fixture.collection.contentOffset.y, fixture.bottom, accuracy: 2)
    fixture.state.footerHeight = 52
    fixture.state.keyboardHeight = 0
    try await fixture.settle()
    XCTAssertEqual(fixture.collection.contentOffset.y, fixture.bottom, accuracy: 2)
    XCTAssertEqual(fixture.collection.adjustedContentInset.bottom, fixture.state.footerHeight, accuracy: 2)
  }

  func testOlderMessageReadingOriginSurvivesGrowingComposerAndKeyboard() async throws {
    let fixture = try Fixture()
    defer { fixture.window.isHidden = true }
    try await fixture.settle()
    fixture.collection.contentOffset.y = 900
    try await fixture.settle()
    let anchor = try fixture.readerAnchor()
    fixture.state.footerHeight = 210
    fixture.state.keyboardHeight = 240
    try await fixture.settle()
    XCTAssertEqual(try fixture.viewportY(anchor.item), anchor.viewportY, accuracy: 2)
    XCTAssertGreaterThan(fixture.bottom - fixture.collection.contentOffset.y, 100)
    fixture.state.keyboardHeight = 0
    fixture.state.footerHeight = 52
    try await fixture.settle()
    XCTAssertEqual(try fixture.viewportY(anchor.item), anchor.viewportY, accuracy: 2)
  }

  func testRepeatedInterruptedKeyboardReservationsDoNotQueueBottomJump() async throws {
    let fixture = try Fixture()
    defer { fixture.window.isHidden = true }
    try await fixture.settle()
    fixture.collection.contentOffset.y = 900
    try await fixture.settle()
    let anchor = try fixture.readerAnchor()
    for height in [CGFloat(240), 0, 300, 120, 0] {
      fixture.state.keyboardHeight = height
      try await fixture.settle()
      XCTAssertEqual(try fixture.viewportY(anchor.item), anchor.viewportY, accuracy: 2)
    }
    try await Task.sleep(for: .milliseconds(400))
    fixture.collection.layoutIfNeeded()
    XCTAssertEqual(try fixture.viewportY(anchor.item), anchor.viewportY, accuracy: 2)
  }
  func testFooterRemovalReleasesOnlyItsReservedSpace() async throws {
    let fixture = try Fixture()
    defer { fixture.window.isHidden = true }
    try await fixture.settle()
    fixture.pinBottom()
    let height = fixture.collection.bounds.height
    fixture.state.footerHeight = 0
    try await fixture.settle()
    XCTAssertEqual(fixture.collection.bounds.height, height, accuracy: 2)
    XCTAssertEqual(fixture.collection.adjustedContentInset.bottom, 0, accuracy: 2)
    XCTAssertEqual(fixture.collection.contentOffset.y, fixture.bottom, accuracy: 2)
  }

  // MARK: - Top Safe Area & Header Overhang Regression Tests

  private struct TopInsetProbeView: View {
    @Environment(\.chatTranscriptTopInset) private var topInset
    let onChange: (CGFloat) -> Void

    var body: some View {
      Color.clear
        .onAppear { onChange(topInset) }
        .onChange(of: topInset) { _, newValue in onChange(newValue) }
    }
  }

  @MainActor @Observable
  final class HeaderToggleState {
    var isActive = true
    var footerHeight: CGFloat = 56
    var keyboardHeight: CGFloat = 0
    var inlineComposerEnabled = false
    var topBannerHeight: CGFloat = 0
    @ObservationIgnored var footerFrame = CGRect.zero
    @ObservationIgnored var topBannerFrame = CGRect.zero
    @ObservationIgnored var observedTopInset: CGFloat = -1
  }

  struct HeaderOverhangScreen: View {
    let state: HeaderToggleState
    let dataSource: TestChatDataSource
    let appState: AppState
    let sceneContext: SceneNavigationContext
      @State private var path = CatbirdNavigationPath()

    var body: some View {
      NavigationStack {
        ChatCollectionViewBridge(
          dataSource: dataSource,
          navigationPath: $path,
          composerConfig: state.inlineComposerEnabled
            ? InlineComposerConfig(onSend: { _ in }, onAttachTapped: {})
            : nil
        )
        .chatTranscriptViewport {
          if !state.inlineComposerEnabled {
            Color.clear.frame(height: state.footerHeight)
              .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.footerFrame = $0 }
          }
        }
        .overlay {
          TopInsetProbeView { state.observedTopInset = $0 }
            .allowsHitTesting(false)
        }
        .chatConversationHeaderOverhang(isActive: state.isActive, onTap: {})
        .navigationTitle("Local peer")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
          if state.isActive {
            ToolbarItem(placement: .principal) {
              ChatConversationHeader(title: "Local peer", onTap: {}) {
                Circle().fill(Color.secondary)
              }
            }
          }
        }
        .chatTranscriptTopBanner {
          if state.topBannerHeight > 0 {
            Color.clear
              .frame(height: state.topBannerHeight)
              .padding(.top, ChatConversationHeaderMetrics.overhang)
              .padding(.bottom, Space.xs)
              .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.topBannerFrame = $0 }
          }
        }
      }
      .environment(appState)
      .environment(sceneContext)
      .environment(\.fontManager, appState.fontManager)
      .safeAreaInset(edge: .bottom, spacing: 0) {
        Color.clear.frame(height: state.keyboardHeight)
      }
    }
  }

  struct TestChatMessage: UnifiedChatMessage {
    let id: String
    let text: String
    let senderID: String
    let senderDisplayName: String?
    var senderAvatarURL: URL? { nil }
    let sentAt = Date(timeIntervalSince1970: 1_780_000_000)
    let isFromCurrentUser: Bool
    var reactions: [UnifiedReaction] { [] }
    var embed: UnifiedEmbed? { nil }
    var sendState: MessageSendState { .sent }
  }

  @MainActor @Observable
  final class TestChatDataSource: UnifiedChatDataSource {
    var messages: [TestChatMessage]
    var draftText = ""
    var isLoading: Bool { false }
    var error: Error? { nil }
    var hasMoreMessages: Bool { false }
    var isGroupConversation: Bool { false }

    init(count: Int = 24) {
      messages = (0..<count).map { index in
        TestChatMessage(
          id: "msg-\(index)",
          text: "Message \(index) spanning transcript viewport",
          senderID: index.isMultiple(of: 2) ? "did:plc:peer" : "did:plc:self",
          senderDisplayName: index.isMultiple(of: 2) ? "Peer" : "Me",
          isFromCurrentUser: !index.isMultiple(of: 2)
        )
      }
    }

    func message(for id: String) -> TestChatMessage? { messages.first { $0.diffableID == id } }
    func loadMessages() async {}
    func loadMoreMessages() async {}
    func sendMessage(text: String) async {}
    func toggleReaction(messageID: String, emoji: String) {}
    func addReaction(messageID: String, emoji: String) {}
    func deleteMessage(messageID: String) async {}
  }

  private func findDescendants<T: UIView>(of root: UIView, as _: T.Type) -> [T] {
    var matches: [T] = []
    if let match = root as? T { matches.append(match) }
    for subview in root.subviews {
      matches.append(contentsOf: findDescendants(of: subview, as: T.self))
    }
    return matches
  }

  private func findController<T: UIViewController>(in root: UIViewController, as _: T.Type) -> T? {
    if let match = root as? T { return match }
    for child in root.children {
      if let found = findController(in: child, as: T.self) { return found }
    }
    return nil
  }

  func testBridgeExtendsEdgeToEdgeBehindSafeAreasAndReservesHeaderOverhang() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let appState = AppState(userDID: "did:plc:viewporttoptest", client: client)
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    let state = HeaderToggleState()
    let dataSource = TestChatDataSource()

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    let host = UIHostingController(
      rootView: HeaderOverhangScreen(
        state: state,
        dataSource: dataSource,
        appState: appState,
        sceneContext: sceneContext
      )
    )
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }

    for _ in 0..<12 {
      try await Task.sleep(for: .milliseconds(25))
      host.view.layoutIfNeeded()
    }

    let collection = try XCTUnwrap(findDescendants(of: window, as: ChatTranscriptCollectionView.self).first)
    let controller = try XCTUnwrap(findController(in: host, as: ChatCollectionViewController<TestChatDataSource>.self))
    let collectionFrame = collection.convert(collection.bounds, to: window)

    // Transcript extends behind top navigation bar and bottom home indicator.
    XCTAssertEqual(collectionFrame.minY, 0, accuracy: 2)
    XCTAssertEqual(collectionFrame.maxY, window.bounds.maxY, accuracy: 2)
    XCTAssertEqual(collection.contentInsetAdjustmentBehavior, .never)

    // Top inset equals navigation bar safe area + hanging capsule overhang (never double-counted).
    XCTAssertGreaterThan(controller.view.safeAreaInsets.top, 0)
    XCTAssertEqual(state.observedTopInset, ChatConversationHeaderMetrics.overhang, accuracy: 0.5)
    let expectedTop = controller.view.safeAreaInsets.top + ChatConversationHeaderMetrics.overhang
    XCTAssertEqual(collection.contentInset.top, expectedTop, accuracy: 2)
    XCTAssertEqual(collection.adjustedContentInset.top, expectedTop, accuracy: 2)
    XCTAssertEqual(collection.verticalScrollIndicatorInsets.top, expectedTop, accuracy: 2)

    // Bottom inset folds bottom safe area + footer height cleanly without double-counting.
    let expectedBottom = controller.view.safeAreaInsets.bottom + state.footerHeight
    XCTAssertEqual(collection.contentInset.bottom, expectedBottom, accuracy: 2)
    XCTAssertEqual(collection.adjustedContentInset.bottom, expectedBottom, accuracy: 2)
    XCTAssertEqual(collectionFrame.maxY - collection.adjustedContentInset.bottom, state.footerFrame.minY, accuracy: 2)

    // Navigation stack child registers the transcript collection for iOS 26 scroll-edge tracking.
    var navOwner: UIViewController = controller
    while let parent = navOwner.parent, !(parent is UINavigationController) {
      navOwner = parent
    }
    if navOwner.parent is UINavigationController {
      XCTAssertTrue(navOwner.contentScrollView(for: .top) === collection)
      XCTAssertTrue(navOwner.contentScrollView(for: .bottom) === collection)
    }

    // Disabling the hanging header drops the extra overhang inset while keeping top safe area.
    state.isActive = false
    for _ in 0..<10 {
      try await Task.sleep(for: .milliseconds(25))
      host.view.layoutIfNeeded()
    }
    XCTAssertEqual(state.observedTopInset, 0, accuracy: 0.5)
    XCTAssertEqual(collection.contentInset.top, controller.view.safeAreaInsets.top, accuracy: 2)
  }

  func testInlineComposerFoldsSafeAreaAndHeaderOverhangCleanly() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let appState = AppState(userDID: "did:plc:viewportmlstest", client: client)
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    let state = HeaderToggleState()
    state.inlineComposerEnabled = true
    let dataSource = TestChatDataSource()

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    let host = UIHostingController(
      rootView: HeaderOverhangScreen(
        state: state,
        dataSource: dataSource,
        appState: appState,
        sceneContext: sceneContext
      )
    )
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }

    for _ in 0..<12 {
      try await Task.sleep(for: .milliseconds(25))
      host.view.layoutIfNeeded()
    }

    let collection = try XCTUnwrap(findDescendants(of: window, as: ChatTranscriptCollectionView.self).first)
    let controller = try XCTUnwrap(findController(in: host, as: ChatCollectionViewController<TestChatDataSource>.self))
    let collectionFrame = collection.convert(collection.bounds, to: window)

    XCTAssertEqual(collectionFrame.minY, 0, accuracy: 2)
    XCTAssertEqual(collectionFrame.maxY, window.bounds.maxY, accuracy: 2)
    XCTAssertEqual(
      collection.contentInset.top,
      controller.view.safeAreaInsets.top + ChatConversationHeaderMetrics.overhang,
      accuracy: 2
    )
    // The transcript clears the whole composer, from its top edge to the bottom.
    let composer = try XCTUnwrap(controller.composerView)
    let composerTop = composer.convert(composer.bounds, to: controller.view).minY
    XCTAssertGreaterThan(composer.bounds.height, 0)
    XCTAssertGreaterThanOrEqual(
      collection.contentInset.bottom,
      controller.view.bounds.maxY - composerTop - 1
    )
    // A tap on the text lands on the text view, not on anything layered above it.
    let textView = composer.textView
    let textCenter = textView.convert(CGPoint(x: textView.bounds.midX, y: textView.bounds.midY), to: window)
    let tapped = try XCTUnwrap(window.hitTest(textCenter, with: nil))
    XCTAssertTrue(tapped === textView || tapped.isDescendant(of: textView), "Tap reached \(tapped)")

    // Removing the inline composer drops composer inset while keeping bottom safe area.
    state.inlineComposerEnabled = false
    state.footerHeight = 0
    for _ in 0..<10 {
      try await Task.sleep(for: .milliseconds(25))
      host.view.layoutIfNeeded()
    }
    XCTAssertEqual(collection.contentInset.bottom, controller.view.safeAreaInsets.bottom, accuracy: 2)
  }

  func testTopSafeAreaBannerShiftsShortTranscriptBelowBanner() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let appState = AppState(userDID: "did:plc:viewportbannertest", client: client)
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    let state = HeaderToggleState()
    state.inlineComposerEnabled = true
    let dataSource = TestChatDataSource(count: 2)

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    let host = UIHostingController(
      rootView: HeaderOverhangScreen(
        state: state,
        dataSource: dataSource,
        appState: appState,
        sceneContext: sceneContext
      )
    )
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }

    for _ in 0..<12 {
      try await Task.sleep(for: .milliseconds(25))
      host.view.layoutIfNeeded()
    }

    let collection = try XCTUnwrap(findDescendants(of: window, as: ChatTranscriptCollectionView.self).first)
    let controller = try XCTUnwrap(findController(in: host, as: ChatCollectionViewController<TestChatDataSource>.self))
    let baselineTopInset = collection.contentInset.top
    XCTAssertEqual(collection.contentOffset.y, -baselineTopInset, accuracy: 2)

    // Mounting a top banner live (e.g. removed-from-group notice) expands safeAreaInsets.top
    // and shifts the resting short transcript below the banner so zero cells overlap it.
    state.topBannerHeight = 96
    for _ in 0..<12 {
      try await Task.sleep(for: .milliseconds(25))
      host.view.layoutIfNeeded()
    }

    XCTAssertGreaterThanOrEqual(collection.contentInset.top, baselineTopInset + 96)
    XCTAssertEqual(collection.contentOffset.y, -collection.contentInset.top, accuracy: 2)
    XCTAssertGreaterThan(state.topBannerFrame.maxY, 0)
    let visibleCells = collection.visibleCells
    XCTAssertFalse(visibleCells.isEmpty)
    for cell in visibleCells {
      let cellFrameInWindow = cell.convert(cell.bounds, to: window)
      XCTAssertGreaterThanOrEqual(
        cellFrameInWindow.minY,
        state.topBannerFrame.maxY - 1,
        "Cell overlapped top banner: cell.minY=\(cellFrameInWindow.minY), banner.maxY=\(state.topBannerFrame.maxY)"
      )
    }

    // Dismissing the banner restores the original top inset and offset cleanly.
    state.topBannerHeight = 0
    for _ in 0..<12 {
      try await Task.sleep(for: .milliseconds(25))
      host.view.layoutIfNeeded()
    }
    XCTAssertEqual(collection.contentInset.top, baselineTopInset, accuracy: 2)
    XCTAssertEqual(collection.contentOffset.y, -baselineTopInset, accuracy: 2)
    _ = controller
  }

  func testBlueskyConversationDirectUIKitControllerUsesFullBoundsAndNativeKeyboardGuide() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let did = "did:plc:bsky-viewport-\(UUID().uuidString.lowercased())"
    let appState = AppState(userDID: did, client: client, regulatoryChecker: NoAgePrompt())
    await appState.ageAccess.refreshRequirements()
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer {
      appState.chatManager.stopAllPolling()
      sceneContext.invalidate()
      appState.cleanup()
    }

    let scene = try XCTUnwrap(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let rootList = UIViewController()
    let nav = CatbirdNavigationController(
      rootViewController: rootList,
      makeViewController: { _ in UIViewController() },
      onRoutesChanged: { _ in }
    )
    let tabs = UITabBarController()
    tabs.viewControllers = [nav]

    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    window.rootViewController = tabs
    window.makeKeyAndVisible()
    defer { window.isHidden = true }

    let factory = CatbirdDestinationViewControllerFactory(
      appState: appState,
      appStateManager: .shared,
      sceneContext: sceneContext,
      shellEnvironment: CatbirdShellEnvironment(),
      onSettingsRoute: { _ in }
    )
    let pushed = factory.makeViewController(
      for: .destination(.conversation("bsky-viewport-convo")),
      pathBinding: sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
    )
    XCTAssertTrue(pushed.hidesBottomBarWhenPushed)
    nav.pushViewController(pushed, animated: false)
    window.layoutIfNeeded()

    let container = try XCTUnwrap(pushed as? AgeProtectedContainerViewController)
    let bskyVC = try XCTUnwrap(container.unwrappedContentController as? BlueskyConversationViewController)
    XCTAssertTrue(bskyVC.hidesBottomBarWhenPushed)
    let chatVC = try XCTUnwrap(bskyVC.collectionViewController)
    XCTAssertTrue(
      chatVC.parent === bskyVC,
      "ChatCollectionViewController must be directly embedded without UIHostingController"
    )
    XCTAssertTrue(pushed.contentScrollView(for: .bottom) === chatVC.collectionView)
    XCTAssertTrue(bskyVC.contentScrollView(for: .all) === chatVC.collectionView)

    // Review Focus #5: zero 83pt tab bar shrink — view fills full container/window bounds
    XCTAssertEqual(bskyVC.view.bounds.size, window.bounds.size)
    XCTAssertEqual(chatVC.view.bounds.size, window.bounds.size)

    let host = try XCTUnwrap(chatVC.composerHostForTesting)
    let bottomConstraint = try XCTUnwrap(host.bottomConstraint)
    XCTAssertTrue(bottomConstraint.secondAnchor === chatVC.view.keyboardLayoutGuide.topAnchor)
    XCTAssertEqual(bottomConstraint.relation, .equal)

    // Verify usesBottomSafeArea behavior: bottom safe area inset pushes keyboardLayoutGuide up.
    let baselineGuideMinY = chatVC.view.keyboardLayoutGuide.layoutFrame.minY
    bskyVC.additionalSafeAreaInsets.bottom = 40
    window.layoutIfNeeded()
    XCTAssertLessThanOrEqual(chatVC.view.keyboardLayoutGuide.layoutFrame.minY, baselineGuideMinY - 1)
    bskyVC.additionalSafeAreaInsets.bottom = 0
    window.layoutIfNeeded()

    if #available(iOS 26.0, *) {
      let composerContainer = try XCTUnwrap(chatVC.composerContainerView)
      let edgeInteractions = composerContainer.interactions.compactMap {
        $0 as? UIScrollEdgeElementContainerInteraction
      }
      let edgeInteraction = try XCTUnwrap(edgeInteractions.first)
      XCTAssertEqual(edgeInteractions.count, 1)
      XCTAssertEqual(edgeInteraction.edge, .bottom)
      XCTAssertTrue(edgeInteraction.scrollView === chatVC.collectionView)
    }

    // Bounds track size transitions cleanly with zero manual bottom inset arithmetic.
    window.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
    window.layoutIfNeeded()
    XCTAssertEqual(bskyVC.view.bounds.size, window.bounds.size)
    XCTAssertEqual(chatVC.view.bounds.size, window.bounds.size)

    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    window.layoutIfNeeded()
    XCTAssertEqual(bskyVC.view.bounds.size, window.bounds.size)
    XCTAssertEqual(chatVC.view.bounds.size, window.bounds.size)
  }

  func testMLSConversationDirectUIKitControllerUsesFullBoundsAndNativeKeyboardGuide() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let did = "did:plc:mls-viewport-\(UUID().uuidString.lowercased())"
    let convoID = "11111111-2222-4333-8444-555555555555"
    let appState = AppState(userDID: did, client: client, regulatoryChecker: NoAgePrompt())
    await appState.ageAccess.refreshRequirements()
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    MLSRequestClassificationStore.shared.recordNotIncomingRequest(convoID, accountDID: did)
    defer {
      appState.chatManager.stopAllPolling()
      sceneContext.invalidate()
      appState.cleanup()
    }

    let scene = try XCTUnwrap(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let rootList = UIViewController()
    let nav = CatbirdNavigationController(
      rootViewController: rootList,
      makeViewController: { _ in UIViewController() },
      onRoutesChanged: { _ in }
    )
    let tabs = UITabBarController()
    tabs.viewControllers = [nav]

    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    window.rootViewController = tabs
    window.makeKeyAndVisible()
    defer { window.isHidden = true }

    let factory = CatbirdDestinationViewControllerFactory(
      appState: appState,
      appStateManager: .shared,
      sceneContext: sceneContext,
      shellEnvironment: CatbirdShellEnvironment(),
      onSettingsRoute: { _ in }
    )
    let pushed = factory.makeViewController(
      for: .destination(.mlsConversation(convoID)),
      pathBinding: sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
    )
    XCTAssertTrue(pushed.hidesBottomBarWhenPushed)
    nav.pushViewController(pushed, animated: false)
    window.layoutIfNeeded()

    let container = try XCTUnwrap(pushed as? AgeProtectedContainerViewController)
    let mlsVC = try XCTUnwrap(container.unwrappedContentController as? MLSConversationViewController)
    XCTAssertTrue(mlsVC.hidesBottomBarWhenPushed)
    for _ in 0..<40 where mlsVC.collectionViewController == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    window.layoutIfNeeded()
    let chatVC = try XCTUnwrap(mlsVC.collectionViewController)
    XCTAssertTrue(
      chatVC.parent === mlsVC,
      "ChatCollectionViewController must be directly embedded without UIHostingController"
    )
    XCTAssertTrue(pushed.contentScrollView(for: .bottom) === chatVC.collectionView)
    XCTAssertTrue(mlsVC.contentScrollView(for: .all) === chatVC.collectionView)
    XCTAssertEqual(mlsVC.view.bounds.size, window.bounds.size)
    XCTAssertEqual(chatVC.view.bounds.size, window.bounds.size)

    let baselineGuideMinY = chatVC.view.keyboardLayoutGuide.layoutFrame.minY
    mlsVC.additionalSafeAreaInsets.bottom = 40
    window.layoutIfNeeded()
    XCTAssertLessThanOrEqual(chatVC.view.keyboardLayoutGuide.layoutFrame.minY, baselineGuideMinY - 1)
    mlsVC.additionalSafeAreaInsets.bottom = 0
    window.layoutIfNeeded()

    window.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
    window.layoutIfNeeded()
    XCTAssertEqual(mlsVC.view.bounds.size, window.bounds.size)
    XCTAssertEqual(chatVC.view.bounds.size, window.bounds.size)

    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    window.layoutIfNeeded()
    XCTAssertEqual(mlsVC.view.bounds.size, window.bounds.size)
    XCTAssertEqual(chatVC.view.bounds.size, window.bounds.size)
  }

}

@Suite("ChatUIKitShellViewportTests", .serialized)
@MainActor
struct ChatUIKitShellViewportTests {
  private struct NoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal { .none }
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  }

  @Test("CatbirdMainTabBarController pushes direct Bluesky and MLS UIKit controllers with full bounds")
  func mainTabBarPushesDirectConversationControllers() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let did = "did:plc:shell-viewport-\(UUID().uuidString.lowercased())"
    let convoID = "11111111-2222-4333-8444-555555555555"
    let appState = AppState(userDID: did, client: client, regulatoryChecker: NoAgePrompt())
    await appState.ageAccess.refreshRequirements()
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    MLSRequestClassificationStore.shared.recordNotIncomingRequest(convoID, accountDID: did)
    defer {
      appState.chatManager.stopAllPolling()
      sceneContext.invalidate()
      appState.cleanup()
    }

    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let tabBar = CatbirdMainTabBarController(
      appState: appState,
      appStateManager: AppStateManager.isolatedForTesting(),
      sceneContext: sceneContext,
      shellEnvironment: CatbirdShellEnvironment()
    )
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    window.rootViewController = tabBar
    window.makeKeyAndVisible()
    defer { window.isHidden = true }

    tabBar.selectedTab = tabBar.messagesTab
    tabBar.view.layoutIfNeeded()

    let split = try #require(tabBar.messagesRootController as? CatbirdAdaptiveSplitController)
    let nav = split.primaryNavigationController

    let pushedBsky = tabBar.destinationFactory.makeViewController(
      for: .destination(.conversation("bsky-shell-convo")),
      pathBinding: sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
    )
    nav.pushViewController(pushedBsky, animated: false)
    window.layoutIfNeeded()
    #expect(tabBar.isTabBarHidden)
    let bskyContainer = try #require(pushedBsky as? AgeProtectedContainerViewController)
    let bskyVC = try #require(bskyContainer.unwrappedContentController as? BlueskyConversationViewController)
    #expect(bskyVC.view.bounds.size == window.bounds.size)

    nav.popToRootViewController(animated: false)
    #expect(!tabBar.isTabBarHidden)
    let pushedMLS = tabBar.destinationFactory.makeViewController(
      for: .destination(.mlsConversation(convoID)),
      pathBinding: sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
    )
    nav.pushViewController(pushedMLS, animated: false)
    window.layoutIfNeeded()
    #expect(tabBar.isTabBarHidden)
    let mlsContainer = try #require(pushedMLS as? AgeProtectedContainerViewController)
    let mlsVC = try #require(mlsContainer.unwrappedContentController as? MLSConversationViewController)
    for _ in 0..<40 where mlsVC.collectionViewController == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    window.layoutIfNeeded()
    let mlsChatVC = try #require(mlsVC.collectionViewController)
    #expect(mlsChatVC.parent === mlsVC)
    #expect(mlsVC.view.bounds.size == window.bounds.size)
    #expect(mlsChatVC.view.bounds.size == window.bounds.size)
  }
}
#endif
