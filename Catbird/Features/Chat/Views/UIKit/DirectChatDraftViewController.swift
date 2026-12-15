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
    private let recipientDID: String
    private let appState: AppState
    private let appStateManager: AppStateManager
    private let sceneContext: SceneNavigationContext
    private let shellEnvironment: CatbirdShellEnvironment
    private let onOpenConversation: @MainActor (ChatConversationKind, String) -> Void
    private let services: DirectChatDraftServices?
    private let fixtureRecipient: NewConversationRecipient?
    private let draftLogger = Logger(subsystem: "blue.catbird", category: "DirectChatDraftVC")

    private let viewState = DirectChatDraftViewState()
    private var bodyHostController: CatbirdHostingController<DirectChatDraftBodyView>?
    private var headerHostController: UIHostingController<CatbirdLeafRootView<AnyView>>?
    private let composerView: ChatComposerView
    private let overhangTapView = UIView()

    private var loadTask: Task<Void, Never>?
    private var readinessTask: Task<Void, Never>?
    private var mlsAllowedObserver: UIKitStateObserver<AppState>?
    private var modelObserver: UIKitStateObserver<DirectChatDraftModel>?
    private var themeObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    private var hasDeliveredHandover = false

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

    // MARK: - Observation & Loading

    private func startObservingEnvironment() {
      self.themeObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { environment in
          _ = environment.catbirdTheme
        },
        onChange: { [weak self] environment in
          self?.applyThemeBackground(environment.catbirdTheme)
        }
      )

      self.mlsAllowedObserver = UIKitStateObserver(
        observing: self.appState,
        tracking: { state in
          _ = state.isMLSRuntimeAllowed
        },
        onChange: { [weak self] _ in
          guard let self, let model = self.viewState.model else { return }
          self.readinessTask?.cancel()
          self.readinessTask = Task { @MainActor in
            await model.refreshReadiness()
          }
        }
      )
    }

    private func observeModel(_ model: DirectChatDraftModel) {
      self.modelObserver?.stopObserving()
      self.modelObserver = UIKitStateObserver(
        observing: model,
        tracking: { observed in
          _ = observed.selectedKind
          _ = observed.isSendBlocked
          _ = observed.text
          _ = observed.handover
          _ = observed.isSelectionSettled
          _ = observed.isSending
        },
        onChange: { [weak self] observed in
          self?.handleModelChanged(observed)
        }
      )
    }

    private func startLoading() {
      self.loadTask?.cancel()
      let accountDID = self.appState.userDID
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        let draft = MLSDirectComposeDraftStore.open(
          accountDID: accountDID,
          recipientDID: self.recipientDID
        )
        if let fixtureRecipient = self.fixtureRecipient {
          self.viewState.recipient = fixtureRecipient
        } else if let handle = draft.recipientHandle {
          self.viewState.recipient = NewConversationRecipient(
            did: self.recipientDID,
            handle: handle,
            displayName: draft.recipientDisplayName,
            avatarURL: draft.recipientAvatarURL
          )
        }
        self.configureShellNavigationItem(self.shellNavigationItem)

        let model = DirectChatDraftModel(
          text: draft.submitted ? "" : draft.text,
          textKind: .encrypted,
          services: self.services ?? .live(appState: self.appState, recipientDID: self.recipientDID)
        )
        self.viewState.model = model
        self.observeModel(model)
        self.syncComposerFromModel()
        self.configureShellNavigationItem(self.shellNavigationItem)

        async let profileTask: Void = self.fixtureRecipient == nil ? self.loadRecipient(accountDID: accountDID) : ()
        async let modelLoad: Void = model.load()
        _ = await (profileTask, modelLoad)
        guard !Task.isCancelled else { return }
        self.handleModelChanged(model)
      }
    }

    private func loadRecipient(accountDID: String) async {
      guard let client = self.appState.atProtoClient,
        let actor = try? ATIdentifier(string: self.recipientDID)
      else { return }
      let response = try? await client.app.bsky.actor.getProfile(
        input: AppBskyActorGetProfile.Parameters(actor: actor)
      )
      guard let profile = response?.1, !Task.isCancelled, self.appState.userDID == accountDID else {
        return
      }
      let loaded = NewConversationRecipient(profile: profile)
      self.viewState.recipient = loaded
      MLSDirectDraftRoute.rememberRecipient(loaded, accountDID: accountDID)
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    private func handleModelChanged(_ model: DirectChatDraftModel) {
      self.syncComposerFromModel()
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.saveDraft(for: model)

      if let handover = model.handover, !self.hasDeliveredHandover {
        self.hasDeliveredHandover = true
        self.onOpenConversation(handover.kind, handover.conversationID)
      }
    }

    private func syncComposerFromModel() {
      guard let model = self.viewState.model else { return }
      let capabilities = ChatComposerCapabilities.firstMessage(model.selectedKind)
      if self.composerView.capabilities != capabilities {
        self.composerView.capabilities = capabilities
      }
      if self.composerView.text != model.text {
        self.composerView.text = model.text
      }
      if self.composerView.isSendBlocked != model.isSendBlocked {
        self.composerView.isSendBlocked = model.isSendBlocked
      }
      let placeholder = DirectChatDraftComposer.placeholder(for: model.selectedKind)
      if self.composerView.placeholderText != placeholder {
        self.composerView.placeholderText = placeholder
      }
    }

    private func saveDraft(for model: DirectChatDraftModel) {
      guard !model.isSending, model.handover == nil, model.isSelectionSettled else { return }
      var draft = MLSDirectComposeDraftStore.open(
        accountDID: self.appState.userDID,
        recipientDID: self.recipientDID
      )
      guard !draft.submitted else { return }
      let text = model.selectedKind == .encrypted ? model.text : ""
      guard draft.text != text else { return }
      draft.text = text
      MLSDirectComposeDraftStore.save(draft)
    }

    // MARK: - Actions & Presentations

    private func selectKind(_ kind: ChatConversationKind) {
      guard let model = self.viewState.model else { return }
      let action = Motion.withAnimation(Motion.instant, reduceMotion: CatbirdUIMotion.isReduceMotionEnabled) {
        model.select(kind)
      }
      switch action {
      case .none:
        break
      case .presentIntroduction:
        self.presentMLSIntroduction()
      case .presentChatSettingsPointer:
        self.presentChatSettingsPointerAlert()
      case .presentAccountNotEligible(let message):
        self.presentNotEligibleAlert(message: message)
      }
    }

    private func openProfile() {
      self.sceneContext.navigationManager.navigate(
        to: .profile(self.recipientDID),
        in: AppNavigationManager.chatTabIndex
      )
    }

    private func presentMLSIntroduction() {
      let intro = MLSIntroSheet(
        onContinue: { [weak self] in
          self?.presentedViewController?.dismiss(animated: true)
          self?.respondToIntroduction(accept: true)
        },
        onNotNow: { [weak self] in
          self?.presentedViewController?.dismiss(animated: true)
          self?.respondToIntroduction(accept: false)
        }
      )
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: intro
      )
      let container = CatbirdModalContainerController(child: host)
      if let sheet = container.sheetPresentationController {
        sheet.detents = [.large()]
        sheet.prefersGrabberVisible = true
      }
      self.present(container, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func respondToIntroduction(accept: Bool) {
      let accountDID = self.appState.userDID
      Task { @MainActor [weak self] in
        guard let self, self.appState.userDID == accountDID else { return }
        do {
          if accept {
            try await self.appState.optInToMLSChat()
          } else {
            try await self.appState.optOutOfMLSChat()
          }
        } catch {
          self.draftLogger.error("Encrypted chat preference change from DirectChatDraftViewController failed")
        }
        guard self.appState.userDID == accountDID, let model = self.viewState.model else { return }
        await model.refreshReadiness()
        if accept, model.encryptedOption == .available {
          _ = model.select(.encrypted)
        }
      }
    }

    private func presentChatSettingsPointerAlert() {
      let alert = UIAlertController(
        title: String(
          localized: "Encrypted Chat Is Off", comment: "Alert title when encrypted chat setting is disabled"),
        message: String(
          localized: "Turn on encrypted chat in Settings > Messages to start an encrypted chat.",
          comment: "Alert message explaining where to turn on encrypted chat"
        ),
        preferredStyle: .alert
      )
      alert.addAction(
        UIAlertAction(
          title: String(localized: "Open Chat Settings", comment: "Button to open chat settings"),
          style: .default
        ) { [weak self] _ in
          self?.presentChatSettingsSheet()
        })
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func presentChatSettingsSheet() {
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: ChatSettingsView()
      )
      let container = CatbirdModalContainerController(child: host)
      if let sheet = container.sheetPresentationController {
        sheet.detents = [.large()]
        sheet.prefersGrabberVisible = true
      }
      self.present(container, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func presentNotEligibleAlert(message: String) {
      let alert = UIAlertController(
        title: String(
          localized: "Encrypted Chat Unavailable",
          comment: "Alert title when account is not eligible for encrypted chat"
        ),
        message: message,
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    // MARK: - Header & Theme Helpers

    private var resolvedTitle: String {
      if let displayName = self.viewState.recipient?.displayName, !displayName.isEmpty {
        return displayName
      }
      if let handle = self.viewState.recipient?.handle, !handle.isEmpty {
        return "@\(handle)"
      }
      return String(
        localized: "New Message",
        comment: "Navigation title when picking a contact for a new message"
      )
    }

    private func updateHeaderView(on navigationItem: UINavigationItem) {
      let recipient = self.viewState.recipient
      let title = self.resolvedTitle
      let isEncrypted = self.viewState.model?.selectedKind == .encrypted
      let headerView = AnyView(
        ChatConversationHeader(
          title: title,
          isEncrypted: isEncrypted,
          onTap: { [weak self] in
            self?.openProfile()
          }
        ) {
          CatbirdAvatar(
            url: recipient?.avatarURL,
            displayName: recipient?.displayName,
            handle: recipient?.handle,
            size: ChatConversationHeaderMetrics.avatarSize,
            did: self.recipientDID
          )
        }
      )

      let wrapped = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: headerView
      )

      if let host = self.headerHostController {
        host.rootView = wrapped
        host.view.invalidateIntrinsicContentSize()
        host.view.sizeToFit()
      } else {
        let host = UIHostingController(rootView: wrapped)
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.sizeToFit()
        self.headerHostController = host
        navigationItem.titleView = host.view
      }
    }

    private func applyThemeBackground(_ theme: CatbirdThemeColors) {
      self.view.backgroundColor = UIColor(theme.surface(.canvas))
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

  // MARK: - SwiftUI Body Host

  @MainActor
  @Observable
  private final class DirectChatDraftViewState {
    var model: DirectChatDraftModel?
    var recipient: NewConversationRecipient?
  }

  private struct DirectChatDraftBodyView: View {
    @Environment(\.catbirdTheme) private var theme

    let recipientDID: String
    let viewState: DirectChatDraftViewState
    let onSelectKind: (ChatConversationKind) -> Void
    let onOpenProfile: () -> Void
    let onOpenConversation: (ChatConversationKind, String) -> Void

    var body: some View {
      if let model = self.viewState.model {
        ScrollView {
          VStack(spacing: Space.lg) {
            self.profileHeader
            DirectChatKindSwitch(
              selected: model.selectedKind,
              encryptedOption: model.encryptedOption,
              isLocked: model.isSending,
              onSelect: self.onSelectKind
            )
            self.kindExplanation(model)
            self.notices(model)
          }
          .padding(.horizontal, Space.xl)
          .padding(.top, Space.x3l)
          .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
      } else {
        Color.clear
      }
    }

    private var profileHeader: some View {
      let recipient = self.viewState.recipient
      return Button(action: self.onOpenProfile) {
        VStack(spacing: Space.sm) {
          CatbirdAvatar(
            url: recipient?.avatarURL,
            displayName: recipient?.displayName,
            handle: recipient?.handle,
            size: AvatarSize.xl,
            did: self.recipientDID
          )
          if let displayName = recipient?.displayName, !displayName.isEmpty {
            Text(verbatim: displayName)
              .appFont(AppTextRole.title3.weight(.semibold))
              .foregroundStyle(self.theme.text(.primary))
          }
          if let handle = recipient?.handle, !handle.isEmpty {
            Text(verbatim: "@\(handle)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(self.theme.text(.secondary))
          }
        }
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.plain)
      .accessibilityHint(
        Text(
          "Opens their profile",
          comment: "Accessibility hint on the recipient header of a new encrypted chat"
        )
      )
      .accessibilityIdentifier("directChatDraft.profile")
    }

    private func kindExplanation(_ model: DirectChatDraftModel) -> some View {
      Label {
        Text(self.explanation(for: model.selectedKind))
      } icon: {
        Image(systemName: model.selectedKind.optionSystemImage)
      }
      .appFont(AppTextRole.footnote)
      .foregroundStyle(self.theme.text(.secondary))
      .multilineTextAlignment(.center)
      .accessibilityIdentifier("directChatDraft.explanation")
    }

    private func explanation(for kind: ChatConversationKind) -> String {
      switch kind {
      case .encrypted:
        return String(
          localized: "Messages are end-to-end encrypted. Your first message is sent as a chat request.",
          comment: "Explanation under the recipient's profile in a new encrypted chat"
        )
      case .bluesky:
        return String(
          localized: "A direct message on Bluesky. It can’t become an encrypted chat later.",
          comment: "Explanation under the recipient's profile in a new Bluesky DM"
        )
      }
    }

    @ViewBuilder
    private func notices(_ model: DirectChatDraftModel) -> some View {
      if case .unavailable(let reason) = model.encryptedOption {
        self.noticeCard(reason, isError: false) {
          if case .unknown = model.capability {
            Button("Try again") {
              Task { await model.retryCapability() }
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
            .accessibilityIdentifier("directChatDraft.retry")
          }
        }
      }
      if let errorMessage = model.errorMessage {
        self.noticeCard(errorMessage, isError: model.waitingConversationID == nil) {
          if let waiting = model.waitingConversationID {
            Button("Open Chat") { self.onOpenConversation(.encrypted, waiting) }
              .buttonStyle(.catbird(.quiet, size: .sm))
          }
        }
      }
    }

    private func noticeCard<Actions: View>(
      _ text: String,
      isError: Bool,
      @ViewBuilder actions: () -> Actions
    ) -> some View {
      VStack(spacing: Space.sm) {
        Text(verbatim: text)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(isError ? self.theme.semantic(.danger) : self.theme.text(.secondary))
          .multilineTextAlignment(.center)
        actions()
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity)
      .catbirdCard(isError ? .notice(.danger) : .embed)
      .accessibilityIdentifier("directChatDraft.notice")
    }
  }
#endif
