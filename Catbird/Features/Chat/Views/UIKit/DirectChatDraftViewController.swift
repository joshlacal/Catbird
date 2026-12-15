#if os(iOS)
  import CatbirdMLSCore
  import Observation
  import OSLog
  import Petrel
  import SwiftUI
  import UIKit

  /// Direct UIKit controller for a new one-to-one chat before its first message creates
  /// either an encrypted MLS conversation or a Bluesky DM.
  ///
  /// Pins the shared `ChatComposerView` directly to `view.keyboardLayoutGuide.topAnchor`
  /// with `usesBottomSafeArea = true` and `hidesBottomBarWhenPushed = true`.
  @MainActor
  final class DirectChatDraftViewController: UIViewController, CatbirdShellChildController,
    ChatComposerDelegate
  {
    let recipientDID: String
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let onOpenConversation: @MainActor (ChatConversationKind, String) -> Void
    let services: DirectChatDraftServices?
    let fixtureRecipient: NewConversationRecipient?
    let draftLogger = Logger(subsystem: "blue.catbird", category: "DirectChatDraftVC")

    let viewState = DirectChatDraftViewState()
    var bodyHostController: CatbirdHostingController<DirectChatDraftBodyView>?
    var headerHostController: UIHostingController<CatbirdLeafRootView<AnyView>>?
    let composerView: ChatComposerView
    private let overhangTapView = UIView()

    var loadTask: Task<Void, Never>?
    var readinessTask: Task<Void, Never>?
    var mlsAllowedObserver: UIKitStateObserver<AppState>?
    var modelObserver: UIKitStateObserver<DirectChatDraftModel>?
    var themeObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    var hasDeliveredHandover = false

    init(
      recipientDID: String,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      onOpenConversation: @escaping @MainActor (ChatConversationKind, String) -> Void,
      services: DirectChatDraftServices? = nil,
      fixtureRecipient: NewConversationRecipient? = nil
    ) {
      self.recipientDID = recipientDID
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.onOpenConversation = onOpenConversation
      self.services = services
      self.fixtureRecipient = fixtureRecipient
      self.composerView = ChatComposerView(fontManager: appState.fontManager)
      super.init(nibName: nil, bundle: nil)
      self.hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.loadTask?.cancel()
      self.readinessTask?.cancel()
      self.mlsAllowedObserver?.stopObserving()
      self.modelObserver?.stopObserving()
      self.themeObserver?.stopObserving()
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
      super.viewDidLoad()
      self.view.keyboardLayoutGuide.usesBottomSafeArea = true
      self.applyThemeBackground(self.shellEnvironment.catbirdTheme)

      self.setupBodyHost()
      self.setupComposer()
      self.setupOverhangTapTarget()
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.startObservingEnvironment()
      self.startLoading()
    }

    // MARK: - CatbirdShellChildController

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = self.resolvedTitle
      navigationItem.largeTitleDisplayMode = .never
      self.updateHeaderView(on: navigationItem)
    }

    // MARK: - Setup

    private func setupBodyHost() {
      let bodyView = DirectChatDraftBodyView(
        recipientDID: self.recipientDID,
        viewState: self.viewState,
        onSelectKind: { [weak self] kind in
          self?.selectKind(kind)
        },
        onOpenProfile: { [weak self] in
          self?.openProfile()
        },
        onOpenConversation: { [weak self] kind, convoID in
          self?.onOpenConversation(kind, convoID)
        }
      )
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        usesTransparentBackground: true,
        rootView: bodyView
      )
      host.safeAreaRegions = .container
      host.additionalSafeAreaInsets = UIEdgeInsets(
        top: ChatConversationHeaderMetrics.overhang,
        left: 0,
        bottom: 0,
        right: 0
      )
      self.bodyHostController = host

      self.addChild(host)
      host.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(host.view)
      host.didMove(toParent: self)
    }

    private func setupComposer() {
      self.composerView.delegate = self
      self.composerView.themeManager = self.appState.themeManager
      self.composerView.translatesAutoresizingMaskIntoConstraints = false
      self.composerView.accessibilityIdentifier = "directChatDraft.composer"
      self.composerView.textView.accessibilityIdentifier = "directChatDraft.composer.text"
      self.composerView.sendButton.accessibilityIdentifier = "directChatDraft.send"
      self.view.addSubview(self.composerView)

      if let bodyView = self.bodyHostController?.view {
        NSLayoutConstraint.activate([
          bodyView.topAnchor.constraint(equalTo: self.view.topAnchor),
          bodyView.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
          bodyView.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
          bodyView.bottomAnchor.constraint(equalTo: self.composerView.topAnchor)
        ])
      }

      NSLayoutConstraint.activate([
        self.composerView.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        self.composerView.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        self.composerView.bottomAnchor.constraint(equalTo: self.view.keyboardLayoutGuide.topAnchor)
      ])
      self.syncComposerFromModel()
    }

    private func setupOverhangTapTarget() {
      self.overhangTapView.translatesAutoresizingMaskIntoConstraints = false
      self.overhangTapView.backgroundColor = .clear
      self.overhangTapView.isAccessibilityElement = false
      let tap = UITapGestureRecognizer(target: self, action: #selector(self.handleOverhangTap))
      self.overhangTapView.addGestureRecognizer(tap)
      self.view.addSubview(self.overhangTapView)

      NSLayoutConstraint.activate([
        self.overhangTapView.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
        self.overhangTapView.centerXAnchor.constraint(equalTo: self.view.centerXAnchor),
        self.overhangTapView.widthAnchor.constraint(equalToConstant: ChatConversationHeaderMetrics.titleMaxWidth),
        self.overhangTapView.heightAnchor.constraint(equalToConstant: ChatConversationHeaderMetrics.overhang)
      ])
    }

    @objc private func handleOverhangTap() {
      self.openProfile()
    }

    // MARK: - ChatComposerDelegate

    func composerDidChangeText(_ composer: ChatComposerView, text: String) {
      self.viewState.model?.text = text
    }

    func composerDidTapSend(_ composer: ChatComposerView, text: String) {
      guard let model = self.viewState.model else { return }
      model.text = ""
      Task { @MainActor in
        await model.send(text)
      }
    }

    func composerDidChangeHeight(_ composer: ChatComposerView, height: CGFloat) {
      composer.invalidateIntrinsicContentSize()
    }

    func composerDidFocus(_ composer: ChatComposerView) {}
    func composerDidRemoveAttachment(_ composer: ChatComposerView) {}
    func composerDidTapAttach(_ composer: ChatComposerView) {}
    func composerDidChangeTypingState(_ composer: ChatComposerView, isTyping: Bool) {}
    func composerDidTapPhoto(_ composer: ChatComposerView) {}
    func composerDidTapGif(_ composer: ChatComposerView) {}
    func composerDidTapSharePost(_ composer: ChatComposerView) {}
    func composerDidPasteImage(_ composer: ChatComposerView, data: Data) {}
    func composerDidTapCancelReply(_ composer: ChatComposerView) {}
    func composerDidTapCancelEdit(_ composer: ChatComposerView) {}
    func composerDidStartVoiceRecording(_ composer: ChatComposerView) {}
    func composerDidLockVoiceRecording(_ composer: ChatComposerView) {}
    func composerDidStopVoiceRecording(_ composer: ChatComposerView) {}
    func composerDidCancelVoiceRecording(_ composer: ChatComposerView) {}
    func composerDidTapSendVoice(_ composer: ChatComposerView) {}
    func composerDidTapDiscardVoice(_ composer: ChatComposerView) {}
  }
#endif
