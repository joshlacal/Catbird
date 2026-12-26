#if os(iOS)
  import CatbirdMLSCore
  import Petrel
  import SwiftUI

  /// Connects the share sheet to the chats of the account and window that opened it.
  struct LivePostShareSheet: View {
    /// Reloads encrypted chats when the session changes, or when the person asks again.
    private struct EncryptedLoad: Equatable {
      // periphery:ignore - used by synthesized Equatable conformance.
      let session: ObjectIdentifier?
      // periphery:ignore - used by synthesized Equatable conformance.
      let attempt: Int
    }

    private let postBox: EquatableBox<AppBskyFeedDefs.PostView>
    private let appState: AppState
    private let sceneContext: SceneNavigationContext
    private let onChoose: (PostShareDestination.Kind) -> Void
    private let onDone: () -> Void

    @State private var services: PostShareLiveServices
    @State private var model: PostShareModel
    @State private var directory: PostShareDirectory
    @State private var people: ShareRecipientSelectionModel
    @State private var encryptedChats = MLSShareConversationLoader()
    @State private var encryptedAttempt = 0
    @State private var blueskyAttempt = 0

    init(
      postBox: EquatableBox<AppBskyFeedDefs.PostView>,
      appState: AppState,
      sceneContext: SceneNavigationContext,
      openedAt: ContinuousClock.Instant,
      onChoose: @escaping (PostShareDestination.Kind) -> Void,
      onDone: @escaping () -> Void
    ) {
      self.postBox = postBox
      self.appState = appState
      self.sceneContext = sceneContext
      self.onChoose = onChoose
      self.onDone = onDone
      let services = PostShareLiveServices(postBox: postBox, appState: appState, sceneContext: sceneContext)
      _services = State(initialValue: services)
      _model = State(initialValue: services.makeModel())
      _directory = State(initialValue: PostShareDirectory(openedAt: openedAt))
      _people = State(initialValue: .live(appState: appState, sceneContext: sceneContext))
    }

    var body: some View {
      PostShareSheet(
        model: model,
        directory: directory,
        people: people,
        quickActions: quickActions,
        showEncryptedChats: openEncryptedChats,
        reloadBlueskyChats: { blueskyAttempt += 1 },
        onQuickAction: choose,
        onDone: onDone
      )
      .onChange(of: appState.chatManager.acceptedConversations, initial: true) { _, conversations in
        directory.setBluesky(
          conversations.map { PostShareTarget(conversation: $0, currentUserDID: sceneContext.accountDID) })
      }
      .onChange(of: appState.chatManager.messageRequests, initial: true) { _, requests in
        directory.requestDIDs = Set(
          requests.filter { PostSharePolicy.isUnansweredRequest($0, account: sceneContext.accountDID) }
            .compactMap { $0.directDisplayMember(currentUserDID: sceneContext.accountDID)?.did.didString() })
      }
      .onChange(of: appState.chatManager.loadingConversations) { noteBlueskyLoad() }
      .task(id: blueskyAttempt) { await loadBlueskyChats() }
      .task(id: EncryptedLoad(session: openSession.map(ObjectIdentifier.init), attempt: encryptedAttempt)) {
        await loadEncryptedChats()
      }
      .onChange(of: encryptedChats.participants) { listEncryptedChats() }
      .onDisappear { encryptedChats.cancel() }
    }

    // MARK: - Quiet row

    private var quickActions: [PostShareQuickAction] {
      PostShareQuickAction.allCases.filter { action in
        switch action {
        case .copyLink: PostSharePolicy.publicLink(for: postBox.value) != nil
        case .image: PostImagePolicy.canShare(postBox.value, appState: appState)
        case .more: PostSharePolicy.publicLink(for: postBox.value) != nil
        }
      }
    }

    private func choose(_ action: PostShareQuickAction) {
      guard services.isOriginValid else { return onDone() }
      switch action {
      case .copyLink:
        if let url = PostSharePolicy.publicLink(for: postBox.value) {
          PostShareDestination.copyLink(url, appState: appState)
        }
        onDone()
      case .image: onChoose(.image)
      case .more: onChoose(.native)
      }
    }

    // MARK: - Chats

    private func loadBlueskyChats() async {
      guard appState.chatManager.acceptedConversations.isEmpty, services.isOriginValid else { return }
      directory.isLoadingBluesky = true
      directory.didFailBluesky = false
      await appState.chatManager.loadConversations(refresh: true)
      noteBlueskyLoad()
    }

    /// Reads the state from the chat list itself, since a load it had already started may still be running.
    private func noteBlueskyLoad() {
      let chats = appState.chatManager
      let isEmpty = chats.acceptedConversations.isEmpty
      directory.isLoadingBluesky = isEmpty && chats.loadingConversations
      directory.didFailBluesky = isEmpty && !chats.loadingConversations && chats.lastConversationsLoadFailed
    }

    /// The encrypted session, if one is already open.
    private var openSession: MLSClientCoordinator? {
      guard let coordinator = appState.mlsCoordinator, !coordinator.isClosedForSession, !coordinator.isHandleClosed
      else { return nil }
      return coordinator
    }

    /// Lists encrypted chats from the open session, and never opens one itself.
    private func loadEncryptedChats() async {
      guard appState.isMLSRuntimeAllowed, let session = openSession else {
        directory.setEncrypted([])
        directory.setEncryptedState(appState.isMLSRuntimeAllowed ? .closed : .off)
        directory.stopWaiting()
        return
      }
      directory.setEncryptedState(.loading)
      async let firstList: Void = directory.holdFirstList()
      await encryptedChats.load(appState: appState, coordinator: session) { [services] in services.isOriginValid }
      guard !Task.isCancelled else { return }
      listEncryptedChats()
      directory.setEncryptedState(encryptedChats.didFail ? .failed : .ready)
      directory.stopWaiting()
      await firstList
    }

    private func listEncryptedChats() {
      directory.setEncrypted(
        encryptedChats.conversations.map {
          PostShareTarget(
            encrypted: $0,
            participants: encryptedChats.participants[$0.conversationID],
            currentUserDID: sceneContext.accountDID
          )
        })
    }

    private func openEncryptedChats() {
      guard directory.encrypted != .loading, services.isOriginValid else { return }
      directory.setEncryptedState(.loading)
      Task {
        if await appState.getOrOpenMLSCoordinator() != nil {
          encryptedAttempt += 1
        } else {
          directory.setEncryptedState(.failed)
        }
      }
    }
  }
#endif
