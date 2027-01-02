#if os(macOS)
  import CatbirdMLSCore
  import Petrel
  import SwiftUI

  // MARK: - macOS Bluesky Conversation Detail

  /// Displays a single Bluesky DM conversation on macOS using the shared ChatListView
  /// for message rendering and UnifiedInputBar for composition.
  struct MacOSBlueskyConversationView: View {
    @Environment(AppState.self) var appState
    @Environment(SceneNavigationContext.self) var sceneContext
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    let convoId: String

    @State var controller: BlueskyConversationDetailController
    @State private var showingEmojiPicker = false
    @State private var emojiPickerMessageID: String?
    @State private var showingPostPicker = false
    @State private var isOnScreen = false
    @State var searchState = ChatInConversationSearchState()
    @State var showingSharedGallery = false
    @State var scrollToMessageRequest: ChatScrollToMessageRequest?
    @State var searchTask: Task<Void, Never>?

    init(convoId: String) {
      self.convoId = convoId
      _controller = State(initialValue: BlueskyConversationDetailController(convoId: convoId))
    }

    private var chatNavigationPath: Binding<CatbirdNavigationPath> {
      sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
    }

    private var chatManager: ChatManager {
      appState.chatManager
    }

    private var currentConversation: ChatBskyConvoDefs.ConvoView? {
      controller.currentConversation(in: chatManager)
    }

    private var isOtherMemberDeleted: Bool {
      controller.isOtherMemberDeleted(in: chatManager, currentUserDID: appState.userDID)
    }

    private var unavailableComposerReason: String? {
      controller.unavailableComposerReason(in: chatManager, currentUserDID: appState.userDID)
    }

    var body: some View {
      Group {
        if let dataSource = controller.dataSource {
          let canCompose = controller.showsComposer(in: chatManager, currentUserDID: appState.userDID)
          VStack(spacing: 0) {
            if searchState.isPresented {
              ChatInlineSearchBar(
                state: searchState,
                onQueryChanged: { handleInChatSearchQueryChanged($0) },
                onStepPrevious: { stepSearchMatch(direction: -1) },
                onStepNext: { stepSearchMatch(direction: 1) },
                onLoadOlderHistory: { loadOlderHistoryForSearch() },
                onDone: { dismissInChatSearch() }
              )
            }
            ChatListView(
              dataSource: dataSource,
              navigationPath: chatNavigationPath,
              onRequestEmojiPicker: { messageID in
                emojiPickerMessageID = messageID
                showingEmojiPicker = true
              },
              onReply: canCompose
                ? { message in
                  controller.beginReply(to: message, in: chatManager, currentUserDID: appState.userDID)
                }
                : nil,
              onReportMessage: { message in
                controller.requestReportMessage(id: message.id)
              },
              onDeleteMessage: { message in
                controller.requestDeleteMessage(id: message.id)
              },
              attachedEmbed: controller.stagedPostEmbed,
              onRemoveEmbed: {
                controller.removeAttachedEmbed()
              },
              onAttachTapped: canCompose ? { showingPostPicker = true } : nil,
              replyBannerTitle: controller.replyBannerTitle,
              replyBannerText: controller.replyBannerText,
              onCancelReply: {
                controller.cancelReply()
              },
              isOtherMemberDeleted: isOtherMemberDeleted,
              unavailableComposerReason: unavailableComposerReason,
              characterLimit: ChatManager.maxMessageGraphemes,
              mentionSource: dataSource.makeMentionSource(),
              mentionSourceID: "bluesky:\(appState.userDID):\(convoId)",
              scrollToMessageRequest: scrollToMessageRequest,
              showsSearchBottomBar: searchState.isPresented,
              onOpenSharedGalleryFromSearch: { openSharedGallery() }
            )
          }
          .overlay {
            BlueskyTranscriptStateOverlayView(
              overlay: controller.transcriptOverlayState,
              onRetry: { Task { await controller.reloadMessages(appState: appState) } }
            )
          }
        } else {
          ProgressView("Loading…")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .background(theme.surface(.canvas))
      .navigationTitle(conversationTitle)
      .toolbar {
        ToolbarItem(placement: .principal) {
          HStack(spacing: Space.xs) {
            Text(conversationTitle)
              .appFont(AppTextRole.headline)
              .foregroundStyle(theme.text(.primary))
              .lineLimit(1)
            if let badgeKind = conversationBadgeKind {
              VerificationBadgeView(kind: badgeKind)
                .appFont(AppTextRole.caption)
            }
            Image(systemName: "bubble.left.and.bubble.right")
              .catbirdSymbol(.inline)
              .foregroundStyle(theme.text(.secondary))
          }
        }
        ToolbarItemGroup(placement: .primaryAction) {
          searchToolbarItems
          ConversationToolbarMenu(conversation: currentConversation)
            .environment(
              \.chatInfoSearchActions,
              ChatInfoSearchActions(
                onSearchInChat: { openInChatSearch() },
                onOpenSharedGallery: { openSharedGallery() }
              )
            )
        }
      }
      .task(id: "\(appState.userDID):\(convoId)") {
        controller.ensureDataSource(appState: appState)
        controller.consumePendingShareIfNeeded(
          sceneContext: sceneContext,
          currentUserDID: appState.userDID
        )
        await controller.loadInitialMessages(appState: appState)
        controller.consumePendingShareIfNeeded(
          sceneContext: sceneContext,
          currentUserDID: appState.userDID
        )
        consumePendingMessageJumpIfNeeded()
      }
      .onAppear {
        isOnScreen = true
        controller.handleOnAppear(appState: appState, isChatTabSelection: true)
        controller.consumePendingShareIfNeeded(
          sceneContext: sceneContext,
          currentUserDID: appState.userDID
        )
        controller.updateReadGate(
          isOnScreen: true,
          isAtBottom: true,
          isSceneActive: scenePhase == .active
        )
        consumePendingMessageJumpIfNeeded()
      }
      .onChange(of: ChatMessageJumpTargetStore.shared.revision) { _, _ in
        consumePendingMessageJumpIfNeeded()
      }
      .onChange(of: controller.dataSource?.messageLoadState) { _, state in
        if state == .loaded {
          consumePendingMessageJumpIfNeeded()
        }
      }
      .onChange(of: PendingChatShareStore.shared.revision) { _, _ in
        controller.consumePendingShareIfNeeded(
          sceneContext: sceneContext,
          currentUserDID: appState.userDID
        )
      }
      .onChange(of: sceneContext.isInvalidated) { _, isInvalidated in
        if isInvalidated {
          controller.clearShareReplacementPrompt()
        }
      }
      .onChange(of: scenePhase) { _, phase in
        controller.updateReadGate(
          isOnScreen: isOnScreen,
          isAtBottom: true,
          isSceneActive: phase == .active
        )
      }
      .onChange(of: controller.dataSource?.messages.count) { oldCount, newCount in
        guard let oldCount, let newCount, newCount > oldCount else { return }
        if controller.dataSource?.messages.last?.isFromCurrentUser == false {
          controller.notifyIncomingMessageArrived()
        }
      }
      .onDisappear {
        isOnScreen = false
        controller.handleOnDisappear(appState: appState)
      }
      .customEmojiPicker(isPresented: $showingEmojiPicker) { emoji in
        guard let messageID = emojiPickerMessageID else { return }
        controller.dataSource?.addReaction(messageID: messageID, emoji: emoji)
        emojiPickerMessageID = nil
      }
      .modifier(
        MacOSBlueskyAlertsModifier(
          controller: controller,
          appState: appState,
          sceneContext: sceneContext
        )
      )
      .sheet(isPresented: $showingSharedGallery) {
        sharedGallerySheet
      }
      .modifier(
        MacOSBlueskySheetsModifier(
          controller: controller,
          convoId: convoId,
          chatManager: chatManager,
          appState: appState,
          showingPostPicker: $showingPostPicker
        )
      )
    }
  }

  extension MacOSBlueskyConversationView {
    // MARK: - Transcript States

    @ViewBuilder
    private var transcriptStateOverlay: some View {
      switch controller.transcriptOverlayState {
      case .none:
        EmptyView()
      case .loading:
        ProgressView()
          .allowsHitTesting(false)
          .fixedSize(horizontal: false, vertical: true)
      case .empty:
        CatbirdEmptyState(
          "Say Hello",
          message: "This conversation is brand new. The first message is yours.",
          mood: .curious
        )
        .fixedSize(horizontal: false, vertical: true)
      case .interrupted:
        ErrorStateView(
          message: String(
            localized: "Try again to load this conversation.",
            comment: "Error state message when a conversation stopped loading before it finished."),
          title: String(
            localized: "Messages Not Loaded",
            comment: "Error state title when a conversation stopped loading before it finished."),
          style: .overlay,
          retryAction: { Task { await controller.reloadMessages(appState: appState) } }
        )
        .fixedSize(horizontal: false, vertical: true)
      case .failed(let message):
        ErrorStateView(
          message: message,
          title: String(localized: "Couldn’t Load Messages", comment: "Error state title when messages fail to load."),
          systemImage: "wifi.exclamationmark",
          style: .overlay,
          retryAction: { Task { await controller.reloadMessages(appState: appState) } }
        )
        .fixedSize(horizontal: false, vertical: true)
      }
    }

    // MARK: - Conversation Info

    var conversationTitle: String {
      controller.conversationTitle(
        in: chatManager,
        currentUserDID: appState.userDID,
        fallback: String(
          localized: "Messages",
          comment: "Fallback navigation title for a direct message conversation on macOS"
        )
      )
    }

    /// Verified badge for a 1:1 conversation header only (single other member).
    private var conversationBadgeKind: VerificationBadgeKind? {
      controller.conversationBadgeKind(in: chatManager, currentUserDID: appState.userDID)
    }
  }

  private struct MacOSBlueskyAlertsModifier: ViewModifier {
    @Bindable var controller: BlueskyConversationDetailController
    let appState: AppState
    let sceneContext: SceneNavigationContext

    func body(content: Content) -> some View {
      content
        .alert("Replace Shared Post?", isPresented: $controller.showingShareReplacementAlert) {
          Button("Keep Current", role: .cancel) {
            controller.keepCurrentSharedPost(
              sceneContext: sceneContext,
              currentUserDID: appState.userDID
            )
          }
          Button("Replace Post") {
            controller.confirmReplaceSharedPost(
              sceneContext: sceneContext,
              currentUserDID: appState.userDID
            )
          }
        } message: {
          Text("Your message already has a post attached. Your text and reply will be kept.")
        }
        .alert(controller.deleteMessagePrompt.title, isPresented: $controller.showingDeleteAlert) {
          Button(controller.deleteMessagePrompt.cancelButtonTitle, role: .cancel) {
            controller.cancelDeleteMessage()
          }
          Button(controller.deleteMessagePrompt.confirmButtonTitle, role: .destructive) {
            Task { await controller.confirmDeleteMessage(appState: appState) }
          }
        } message: {
          Text(verbatim: controller.deleteMessagePrompt.message)
        }
    }
  }

  private struct MacOSBlueskySheetsModifier: ViewModifier {
    @Bindable var controller: BlueskyConversationDetailController
    let convoId: String
    let chatManager: ChatManager
    let appState: AppState
    @Binding var showingPostPicker: Bool

    func body(content: Content) -> some View {
      content
        .sheet(
          isPresented: $controller.showingReportSheet,
          onDismiss: { controller.dismissReportMessage() },
          content: {
            if let originalMessage = controller.originalMessageToReport(in: chatManager) {
              ReportChatMessageView(
                message: originalMessage,
                convoId: convoId,
                onDismiss: { controller.dismissReportMessage() }
              )
              .environment(appState)
              .frame(minWidth: 420, minHeight: 460)
            }
          }
        )
        .sheet(isPresented: $showingPostPicker) {
          MLSPostPickerView { post in
            controller.attachPost(post)
          }
          .environment(appState)
          .frame(minWidth: 460, minHeight: 520)
        }
    }
  }
#endif
