#if os(iOS)
  import CatbirdMLSCore
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  @Suite("ChatCollectionViewController pending scroll to message")
  @MainActor
  struct ChatCollectionViewScrollToMessageTests {
    private let conversationID = "33333333-3333-4333-8333-333333333333"
    private let userDID = "did:plc:scrolltest"

    @Test("Requesting a message before the initial snapshot applies scrolls to it after first populate")
    func requestBeforeInitialSnapshotScrollsAfterPopulate() async throws {
      let rows = makeMLSRows(range: 1...40)
      let fixture = await makeFixture(pages: [rows])
      defer { fixture.tearDown() }

      #expect(fixture.controller.messageIndexPath(for: "msg-1") == nil)
      fixture.controller.scrollToMessageWithSearchHighlight(id: "msg-1")
      #expect(
        fixture.controller.pendingMessageScrollRequest
          == ChatPendingMessageScrollRequest(id: "msg-1", highlight: true)
      )

      await fixture.dataSource.loadMessages()
      try await waitUntil("initial snapshot applied and pending scroll consumed") {
        fixture.controller.hasPerformedInitialScroll
          && fixture.controller.pendingMessageScrollRequest == nil
      }

      let targetIndexPath = try #require(fixture.controller.messageIndexPath(for: "msg-1"))
      try await waitUntil("transcript scrolled to requested message") {
        fixture.isItemVisible(at: targetIndexPath)
      }
      #expect(fixture.isItemVisible(at: targetIndexPath))
    }

    @Test("Requesting an older message before its page snapshot applies scrolls to it once prepended")
    func requestBeforeOlderPageSnapshotScrollsAfterPrepend() async throws {
      let recentPage = makeMLSRows(range: 21...70)
      let olderPage = makeMLSRows(range: 1...20)
      let fixture = await makeFixture(pages: [recentPage])
      defer { fixture.tearDown() }

      await fixture.dataSource.loadMessages()
      try await waitUntil("initial page snapshot applied") {
        fixture.controller.hasPerformedInitialScroll
          && fixture.controller.messageIndexPath(for: "msg-70") != nil
      }

      // Mirror MLSConversationViewController+Search: the older page is in dataSource.messages
      // before ChatCollectionViewController applies the updated snapshot in a later main-actor turn.
      fixture.dataSource.applyWindowReloadForTesting(olderPage + recentPage)
      #expect(fixture.dataSource.message(for: "msg-1") != nil)
      #expect(fixture.controller.messageIndexPath(for: "msg-1") == nil)
      fixture.controller.scrollToMessageWithSearchHighlight(id: "msg-1")
      #expect(
        fixture.controller.pendingMessageScrollRequest
          == ChatPendingMessageScrollRequest(id: "msg-1", highlight: true)
      )

      try await waitUntil("older page snapshot applied and pending scroll consumed") {
        fixture.controller.messageIndexPath(for: "msg-1") != nil
          && fixture.controller.pendingMessageScrollRequest == nil
      }

      let targetIndexPath = try #require(fixture.controller.messageIndexPath(for: "msg-1"))
      try await waitUntil("transcript scrolled to older message") {
        fixture.isItemVisible(at: targetIndexPath)
      }
      #expect(fixture.isItemVisible(at: targetIndexPath))
    }

    @Test("Newer scroll request replaces the remembered one and dismantle clears it")
    func newerRequestReplacesRememberedAndDismantleClears() async throws {
      let rows = makeMLSRows(range: 1...40)
      let fixture = await makeFixture(pages: [rows])
      defer { fixture.tearDown() }

      fixture.controller.scrollToMessage(id: "msg-1", highlight: true)
      #expect(
        fixture.controller.pendingMessageScrollRequest
          == ChatPendingMessageScrollRequest(id: "msg-1", highlight: true)
      )

      fixture.controller.scrollToMessage(id: "msg-5", highlight: false)
      #expect(
        fixture.controller.pendingMessageScrollRequest
          == ChatPendingMessageScrollRequest(id: "msg-5", highlight: false)
      )

      fixture.controller.dismantle()
      #expect(fixture.controller.pendingMessageScrollRequest == nil)
    }

    @Test("Dragging the transcript clears a pending scroll request so a later snapshot does not scroll")
    func draggingTranscriptClearsPendingScrollRequest() async throws {
      let recentPage = makeMLSRows(range: 21...70)
      let olderPage = makeMLSRows(range: 1...20)
      let fixture = await makeFixture(pages: [recentPage])
      defer { fixture.tearDown() }

      await fixture.dataSource.loadMessages()
      try await waitUntil("initial page snapshot applied") {
        fixture.controller.hasPerformedInitialScroll
          && fixture.controller.messageIndexPath(for: "msg-70") != nil
      }

      #expect(fixture.controller.messageIndexPath(for: "msg-1") == nil)
      fixture.controller.scrollToMessageWithSearchHighlight(id: "msg-1")
      #expect(
        fixture.controller.pendingMessageScrollRequest
          == ChatPendingMessageScrollRequest(id: "msg-1", highlight: true)
      )

      fixture.controller.scrollViewWillBeginDragging(fixture.controller.collectionView)
      #expect(fixture.controller.pendingMessageScrollRequest == nil)

      fixture.dataSource.applyWindowReloadForTesting(olderPage + recentPage)
      try await waitUntil("older page snapshot applied") {
        fixture.controller.messageIndexPath(for: "msg-1") != nil
      }

      try await Task.sleep(for: .milliseconds(50))
      let olderIndexPath = try #require(fixture.controller.messageIndexPath(for: "msg-1"))
      let latestIndexPath = try #require(fixture.controller.messageIndexPath(for: "msg-70"))
      #expect(fixture.controller.pendingMessageScrollRequest == nil)
      #expect(!fixture.isItemVisible(at: olderIndexPath))
      #expect(fixture.isItemVisible(at: latestIndexPath))
    }

    private func makeFixture(pages: [[MLSMessageRow]]) async -> ScrollTestFixture {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(userDID: userDID, client: client)
      let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
      let pageProvider = MLSStubPageProvider(pages: pages)
      let performer = MLSMessageActionPerformer(
        edit: { _, _, _ in },
        unsend: { _, _ in },
        listMessages: { _, _, beforeSeq in
          pageProvider.nextPage(beforeSeq: beforeSeq.map(Int64.init))
        }
      )
      let dataSource = MLSConversationDataSource(
        conversationId: conversationID,
        currentUserDID: userDID,
        appState: nil,
        actionPerformer: performer
      )
      let controller = ChatCollectionViewController(
        dataSource: dataSource,
        navigationPath: .constant(CatbirdNavigationPath()),
        appState: appState,
        sceneContext: scene
      )
      let window = makeHostWindow(rootViewController: controller)
      controller.loadViewIfNeeded()
      controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 400)
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      return ScrollTestFixture(
        appState: appState,
        scene: scene,
        dataSource: dataSource,
        controller: controller,
        window: window
      )
    }

    private func makeHostWindow(rootViewController: UIViewController) -> UIWindow? {
      guard
        let windowScene = UIApplication.shared.connectedScenes
          .compactMap({ $0 as? UIWindowScene })
          .first
      else {
        return nil
      }
      let window = UIWindow(windowScene: windowScene)
      window.frame = CGRect(x: 0, y: 0, width: 390, height: 400)
      window.rootViewController = rootViewController
      window.makeKeyAndVisible()
      return window
    }

    private func makeMLSRows(range: ClosedRange<Int>) -> [MLSMessageRow] {
      range.map { index in
        MLSMessageRow(
          messageId: "msg-\(index)",
          conversationId: conversationID,
          groupId: Data(),
          epoch: 1,
          seq: Int64(index),
          senderDid: userDID,
          senderDeviceId: "dev-1",
          plaintextJson: "{\"text\":\"Scroll test message \(index)\"}",
          createdAtMs: Int64(1_700_000_000_000 + index * 1000),
          isOwn: true
        )
      }
    }

    private func waitUntil(
      _ description: String,
      timeout: Duration = .seconds(3),
      condition: () -> Bool
    ) async throws {
      let deadline = ContinuousClock.now + timeout
      while !condition() {
        if ContinuousClock.now >= deadline {
          Issue.record("Timed out waiting for: \(description)")
          return
        }
        try await Task.sleep(for: .milliseconds(20))
      }
    }
  }

  @MainActor
  private struct ScrollTestFixture {
    let appState: AppState
    let scene: SceneNavigationContext
    let dataSource: MLSConversationDataSource
    let controller: ChatCollectionViewController<MLSConversationDataSource>
    let window: UIWindow?

    func isItemVisible(at indexPath: IndexPath) -> Bool {
      controller.collectionView.layoutIfNeeded()
      if controller.collectionView.indexPathsForVisibleItems.contains(indexPath) {
        return true
      }
      guard let attributes = controller.collectionView.layoutAttributesForItem(at: indexPath) else {
        return false
      }
      return controller.collectionView.bounds.intersects(attributes.frame)
    }

    func tearDown() {
      controller.dismantle()
      window?.isHidden = true
      window?.rootViewController = nil
    }
  }

  @MainActor
  private final class MLSStubPageProvider {
    private var pages: [[MLSMessageRow]]

    init(pages: [[MLSMessageRow]]) {
      self.pages = pages
    }

    func nextPage(beforeSeq: Int64?) -> [MLSMessageRow] {
      _ = beforeSeq
      guard !pages.isEmpty else { return [] }
      return pages.removeFirst()
    }
  }
#endif
