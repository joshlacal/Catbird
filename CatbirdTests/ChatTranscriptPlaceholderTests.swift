#if os(iOS)
  import Petrel
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  /// What a chat shows where its messages will be: the greeting in a new chat, or the failure
  /// when messages do not load.
  @Suite("Chat transcript placeholder", .serialized)
  @MainActor
  struct ChatTranscriptPlaceholderTests {
    @Test("A Bluesky chat centers it where the messages go, at full width")
    func blueskyPlaceholderIsCentered() async throws {
      let screen = try await BlueskyScreen()
      defer { screen.close() }

      screen.shell.expectCentered(screen.placeholder, in: screen.transcript)
    }

    @Test("An encrypted chat centers it where the messages go, at full width")
    func encryptedPlaceholderIsCentered() async throws {
      let screen = try await EncryptedScreen()
      defer { screen.close() }

      screen.shell.expectCentered(screen.greeting, in: screen.transcript)
    }

    @Test("The input is drawn over it")
    func inputLiesOverPlaceholder() async throws {
      let screen = try await BlueskyScreen()
      defer { screen.close() }

      let layers = screen.transcript.view.subviews
      let placeholder = try #require(layers.firstIndex { screen.placeholder.isDescendant(of: $0) })
      let input = try #require(layers.firstIndex { $0 === screen.transcript.composerContainerView })
      #expect(placeholder < input)
    }

    @Test("A swipe down over it puts the keyboard away")
    func swipeOverPlaceholderDismissesKeyboard() async throws {
      let screen = try await BlueskyScreen()
      defer { screen.close() }

      let swiped = try #require(screen.shell.scrollViewUnderSwipe(in: screen.transcript))
      #expect(swiped.keyboardDismissMode == .interactive)
    }

    @Test("Pulling it down leaves it where it is", arguments: [false, true])
    func pullLeavesPlaceholderInPlace(tall: Bool) async throws {
      let screen = try await BlueskyScreen(textSize: tall ? .accessibility5 : .large)
      defer { screen.close() }
      if tall { try await screen.overfill() }
      let scroll = try #require(screen.shell.scrollViewUnderSwipe(in: screen.transcript))
      let resting = screen.shell.frame(of: screen.placeholder)

      scroll.contentOffset.y -= 100
      screen.shell.window.layoutIfNeeded()
      #expect(abs(screen.shell.frame(of: screen.placeholder).minY - resting.minY) <= 1)
    }

    @Test("Text too tall for the space scrolls clear of the input")
    func tallPlaceholderScrolls() async throws {
      let screen = try await BlueskyScreen(textSize: .accessibility5)
      defer { screen.close() }
      try await screen.overfill()
      let scroll = try #require(screen.shell.scrollViewUnderSwipe(in: screen.transcript))

      scroll.contentOffset.y = scroll.contentSize.height + scroll.contentInset.bottom - scroll.bounds.height
      screen.shell.window.layoutIfNeeded()
      let clear = screen.shell.messageArea(of: screen.transcript)
      #expect(screen.shell.frame(of: screen.placeholder).maxY <= clear.maxY + 1)
    }

    @Test("It steps aside once the chat has a message")
    func messagesReplacePlaceholder() async throws {
      let screen = try await BlueskyScreen()
      defer { screen.close() }

      try #require(screen.chat.controller.dataSource).beginPendingSend(text: "Hello")
      #expect(try await screen.shell.swipeReachesMessages(of: screen.transcript))
    }

    @Test("An encrypted chat's greeting steps aside for its first message")
    func firstMessageReplacesGreeting() async throws {
      let screen = try await EncryptedScreen()
      defer { screen.close() }

      try #require(screen.chat.controller.dataSource).beginPendingSend(text: "Hello", embed: nil)
      #expect(try await screen.shell.swipeReachesMessages(of: screen.transcript))
    }
  }

  /// A Bluesky chat with no messages.
  @MainActor
  private struct BlueskyScreen {
    let shell: ChatShell
    let chat: BlueskyConversationViewController
    let transcript: ChatCollectionViewController<BlueskyConversationDataSource>
    let placeholder: UIView

    init(textSize: DynamicTypeSize = .large) async throws {
      self.shell = try await ChatShell(.conversation("placeholder-convo"), textSize: textSize)
      self.chat = try #require(self.shell.chat as? BlueskyConversationViewController)
      self.transcript = try #require(self.chat.collectionViewController)
      self.placeholder = try #require(self.chat.stateOverlayHostController?.view)
    }

    /// Shows a failure that is too tall, in the largest text, for the space over a raised input.
    func overfill() async throws {
      self.shell.raiseInput(by: 420)
      self.chat.overlayState.overlay = .failed(message: "Check your connection and try again.")
      let space = self.shell.messageArea(of: self.transcript).height
      for _ in 0..<100 where self.placeholder.bounds.height <= space {
        try await Task.sleep(for: .milliseconds(10))
        self.shell.window.layoutIfNeeded()
      }
      try #require(self.placeholder.bounds.height > space)
    }

    func close() {
      self.shell.close()
    }
  }

  /// An encrypted chat with no messages.
  @MainActor
  private struct EncryptedScreen {
    let shell: ChatShell
    let chat: MLSConversationViewController
    let transcript: ChatCollectionViewController<MLSConversationDataSource>
    let greeting: UIView

    init() async throws {
      let convoID = "11111111-2222-4333-8444-555555555555"
      self.shell = try await ChatShell(.mlsConversation(convoID)) { did in
        MLSRequestClassificationStore.shared.recordNotIncomingRequest(convoID, accountDID: did)
      }
      self.chat = try #require(self.shell.chat as? MLSConversationViewController)
      // A chat with nothing stored on this device keeps its greeting hidden, so ask for it here.
      for _ in 0..<100 where (self.chat.emptyHostController?.view.bounds.height ?? 0) == 0 {
        try await Task.sleep(for: .milliseconds(10))
        self.chat.overlayState.overlay = .empty
        self.shell.window.layoutIfNeeded()
      }
      self.transcript = try #require(self.chat.collectionViewController)
      self.greeting = try #require(self.chat.emptyHostController?.view)
      try #require(self.greeting.bounds.height > 0)
    }

    func close() {
      self.shell.close()
    }
  }

  /// One chat, pushed the way the app pushes it, in a window the size of a phone.
  @MainActor
  private struct ChatShell {
    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    let chat: UIViewController
    let window: UIWindow
    private let appState: AppState
    private let sceneContext: SceneNavigationContext

    init(
      _ destination: NavigationDestination,
      textSize: DynamicTypeSize = .large,
      prepare: (String) -> Void = { _ in }
    ) async throws {
      let did = "did:plc:placeholder-\(UUID().uuidString.lowercased())"
      let client = try await ATProtoClient(baseURL: #require(URL(string: "https://placeholder.invalid")))
      self.appState = AppState(userDID: did, client: client, regulatoryChecker: NoAgePrompt())
      await self.appState.ageAccess.refreshRequirements()
      self.sceneContext = SceneNavigationContext(appState: self.appState, sceneID: UUID())
      prepare(did)

      let factory = CatbirdDestinationViewControllerFactory(
        appState: self.appState,
        appStateManager: .shared,
        sceneContext: self.sceneContext,
        shellEnvironment: CatbirdShellEnvironment(dynamicTypeSize: textSize),
        onSettingsRoute: { _ in }
      )
      let pushed = factory.makeViewController(
        for: .destination(destination),
        pathBinding: self.sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
      )
      let navigation = CatbirdNavigationController(
        rootViewController: UIViewController(),
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { _ in }
      )
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      self.window = UIWindow(windowScene: scene)
      self.window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
      self.window.rootViewController = navigation
      self.window.makeKeyAndVisible()
      navigation.pushViewController(pushed, animated: false)
      self.window.layoutIfNeeded()

      let container = try #require(pushed as? AgeProtectedContainerViewController)
      self.chat = try #require(container.unwrappedContentController)
    }

    func close() {
      self.window.isHidden = true
      self.appState.chatManager.stopAllPolling()
      self.sceneContext.invalidate()
      self.appState.cleanup()
    }

    /// The input rides the bottom safe area, as it does the keyboard.
    func raiseInput(by height: CGFloat) {
      self.chat.additionalSafeAreaInsets.bottom = height
      self.window.layoutIfNeeded()
    }

    /// The space between the header and the input, where the messages go.
    func messageArea<DataSource: UnifiedChatDataSource>(
      of transcript: ChatCollectionViewController<DataSource>
    ) -> CGRect {
      self.window.bounds.inset(by: transcript.collectionView.contentInset)
    }

    func frame(of view: UIView) -> CGRect {
      view.convert(view.bounds, to: self.window)
    }

    func scrollViewUnderSwipe<DataSource: UnifiedChatDataSource>(
      in transcript: ChatCollectionViewController<DataSource>
    ) -> UIScrollView? {
      let area = self.messageArea(of: transcript)
      var view = self.window.hitTest(CGPoint(x: area.midX, y: area.midY), with: nil)
      while let current = view, !(current is UIScrollView) { view = current.superview }
      return view as? UIScrollView
    }

    /// Waits for a swipe over the chat to land on its messages.
    func swipeReachesMessages<DataSource: UnifiedChatDataSource>(
      of transcript: ChatCollectionViewController<DataSource>
    ) async throws -> Bool {
      let messages: UIScrollView = transcript.collectionView
      for _ in 0..<200 where self.scrollViewUnderSwipe(in: transcript) !== messages {
        try await Task.sleep(for: .milliseconds(10))
      }
      return self.scrollViewUnderSwipe(in: transcript) === messages
    }

    func expectCentered<DataSource: UnifiedChatDataSource>(
      _ placeholder: UIView, in transcript: ChatCollectionViewController<DataSource>
    ) {
      for height in [0, 420] as [CGFloat] {
        self.raiseInput(by: height)
        let area = self.messageArea(of: transcript)
        let frame = self.frame(of: placeholder)
        #expect(abs(frame.width - area.width) <= 1, "input raised by \(height)")
        #expect(abs(frame.midY - area.midY) <= 1, "input raised by \(height)")
      }
    }
  }
#endif
