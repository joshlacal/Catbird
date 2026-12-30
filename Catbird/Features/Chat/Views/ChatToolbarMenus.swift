import SwiftUI
import Petrel
import CatbirdMLSCore


// MARK: - Toolbar and Context Menu Components

/// Toolbar menu for the main chat list
struct ChatToolbarMenu: View {
  @Environment(AppState.self) private var appState
  @State private var showingSettings = false
  
  var body: some View {
    Menu {
      Button {
        Task {
          ChatInboxTriageStore.clearAllManualUnread(accountDID: appState.userDID)
          appState.updateChatUnreadCount()
          appState.updateMLSUnreadCount()
          _ = await appState.chatManager.markAllConversationsAsRead()
          _ = await appState.markAllMLSConversationsAsRead()
        }
      } label: {
        Label("Mark All as Read", systemImage: "envelope.open")
      }
      
      Divider()
      
      Button {
        showingSettings = true
      } label: {
        Label("Chat Settings", systemImage: "gear")
      }
    } label: {
      Label("More", systemImage: "ellipsis")
    }
    .sheet(isPresented: $showingSettings) {
      ChatSettingsView()
    }
  }
}

#if os(macOS)
  /// Toolbar menu for individual conversations
  struct ConversationToolbarMenu: View {
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    let conversation: ChatBskyConvoDefs.ConvoView?
    @State private var showingSettings = false
    @State private var showingUpgradeToEncrypted = false
    @State private var showingStartEncryptedGroup = false

    private var directPeerParticipant: MLSParticipantViewModel? {
      guard let convo = conversation,
        !convo.isGroupConversation,
        let member = convo.directDisplayMember(currentUserDID: appState.userDID),
        !member.isDeletedBlueskyChatAccount
      else {
        return nil
      }
      return MLSParticipantViewModel(
        id: member.did.didString(),
        handle: member.handle.description,
        displayName: member.displayName,
        avatarURL: member.finalAvatarURL()
      )
    }

    var body: some View {
      Menu {
        if let convo = conversation {
          Button {
            Task {
              await appState.chatManager.markConversationAsRead(convoId: convo.id)
            }
          } label: {
            Label("Mark as Read", systemImage: "envelope.open")
          }
          .disabled(convo.unreadCount == 0)

          Button {
            if convo.muted {
              Task { await appState.chatManager.unmuteConversation(convoId: convo.id) }
            } else {
              Task { await appState.chatManager.muteConversation(convoId: convo.id) }
            }
          } label: {
            if convo.muted {
              Label("Unmute", systemImage: "bell")
            } else {
              Label("Mute", systemImage: "bell.slash")
            }
          }

          Divider()

          if convo.isGroupConversation {
            Button {
              showingUpgradeToEncrypted = true
            } label: {
              Label("Upgrade to Encrypted Group", systemImage: "lock.shield.fill")
            }
          } else if directPeerParticipant != nil {
            Button {
              showingUpgradeToEncrypted = true
            } label: {
              Label("Upgrade to Encrypted Chat", systemImage: "lock.shield.fill")
            }

            Button {
              showingStartEncryptedGroup = true
            } label: {
              Label("Start Encrypted Group", systemImage: "person.2.fill")
            }
          }

          Divider()

          Button {
            showingSettings = true
          } label: {
            Label("Conversation Info", systemImage: "info.circle")
          }
        }
      } label: {
        Label("More", systemImage: "ellipsis")
      }
      .sheet(isPresented: $showingSettings) {
        if let convo = conversation {
          ConversationManagementView(conversation: convo)
        }
      }
      .sheet(isPresented: $showingUpgradeToEncrypted) {
        if let convo = conversation {
          UpgradeBlueskyChatSheet(
            conversation: convo,
            currentUserDID: appState.userDID
          )
          .platformAgeProtected(.groupMessaging)
          .applyAppStateEnvironment(appState)
          .environment(sceneContext)
        }
      }
      .sheet(isPresented: $showingStartEncryptedGroup) {
        if let peer = directPeerParticipant {
          NewConversationView(
            initialGroupPrefill: EncryptedGroupPrefill(participants: [peer])
          )
          .platformAgeProtected(.groupMessaging)
          .applyAppStateEnvironment(appState)
          .environment(sceneContext)
        }
      }
    }
  }
#endif

/// Context menu plus its confirmation alerts/sheet for conversation rows.
///
/// A `ViewModifier` on purpose: SwiftUI tears down `.contextMenu` content the
/// moment a menu item is tapped, so state and `.alert`/`.sheet` modifiers
/// living inside the menu content can never present. Attaching them to the
/// row keeps the presentation state in a hierarchy that survives dismissal.
struct ConversationContextMenu: ViewModifier {
  @Environment(AppState.self) private var appState
  let conversation: ChatBskyConvoDefs.ConvoView
  var isPinned: Bool = false
  var isEffectivelyUnread: Bool? = nil
  var onToggleRead: (() -> Void)? = nil
  var onTogglePin: (() -> Void)? = nil
  var onRequestLeave: ((ChatBskyConvoDefs.ConvoView, Bool) -> Void)?
  @State private var showingSettings = false
  @State private var localLeavePrompt: ChatInboxPrompt?

  /// Group owners can't leave until the group is locked (`OwnerCannotLeave`),
  /// so they get the lock-then-leave confirmation instead.
  private var isOwnedGroup: Bool {
    conversation.isOwnedGroupConversation(currentUserDID: appState.userDID)
  }

  private var resolvedEffectivelyUnread: Bool {
    isEffectivelyUnread
      ?? (conversation.unreadCount > 0
        || ChatInboxTriageStore.isManuallyUnread(
          accountDID: appState.userDID,
          conversationID: conversation.id
        ))
  }

  func body(content: Content) -> some View {
    content
      .contextMenu {
        Button {
          if let onToggleRead {
            onToggleRead()
          } else if resolvedEffectivelyUnread {
            ChatInboxTriageStore.clearManualUnread(
              accountDID: appState.userDID,
              conversationID: conversation.id
            )
            appState.updateChatUnreadCount()
            if conversation.unreadCount > 0 {
              Task {
                await appState.chatManager.markConversationAsRead(convoId: conversation.id)
                appState.updateChatUnreadCount()
              }
            }
          } else {
            ChatInboxTriageStore.setManuallyUnread(
              true,
              accountDID: appState.userDID,
              conversationID: conversation.id
            )
            appState.updateChatUnreadCount()
          }
        } label: {
          if resolvedEffectivelyUnread {
            Label("Mark as Read", systemImage: "envelope.open")
          } else {
            Label("Mark as Unread", systemImage: "envelope.badge")
          }
        }

        if let onTogglePin {
          Button(action: onTogglePin) {
            if isPinned {
              Label("Unpin", systemImage: "pin.slash")
            } else {
              Label("Pin", systemImage: "pin")
            }
          }
        }

        Button {
          if conversation.muted {
            Task { await appState.chatManager.unmuteConversation(convoId: conversation.id) }
          } else {
            Task { await appState.chatManager.muteConversation(convoId: conversation.id) }
          }
        } label: {
          if conversation.muted {
            Label("Unmute", systemImage: "bell")
          } else {
            Label("Mute", systemImage: "bell.slash")
          }
        }

        Divider()

        Button {
          showingSettings = true
        } label: {
          Label("Conversation Info", systemImage: "info.circle")
        }

        Button(role: .destructive) {
          if let onRequestLeave {
            onRequestLeave(conversation, isOwnedGroup)
          } else {
            localLeavePrompt = .leaveBluesky(conversation, isOwnedGroup: isOwnedGroup)
          }
        } label: {
          if isOwnedGroup {
            Label("Lock & Leave Group", systemImage: "rectangle.portrait.and.arrow.right")
          } else {
            Label("Leave Conversation", systemImage: "rectangle.portrait.and.arrow.right")
          }
        }
      }
      .sheet(isPresented: $showingSettings) {
        ConversationManagementView(conversation: conversation)
      }
      .alert(
        localLeavePrompt?.title ?? "",
        isPresented: Binding(
          get: { localLeavePrompt != nil },
          set: { if !$0 { localLeavePrompt = nil } }
        ),
        presenting: localLeavePrompt
      ) { prompt in
        Button(prompt.cancelButtonTitle, role: .cancel) {
          localLeavePrompt = nil
        }
        Button(prompt.confirmButtonTitle, role: .destructive) {
          localLeavePrompt = nil
          if case .confirmLeaveBluesky(let convo, let ownedGroup) = prompt.kind {
            Task {
              if ownedGroup {
                await appState.chatManager.lockAndLeaveConversation(convoId: convo.id)
              } else {
                await appState.chatManager.leaveConversation(convoId: convo.id)
              }
            }
          }
        }
      } message: { prompt in
        Text(verbatim: prompt.message)
      }
  }
}

/// Button to show message requests with badge for unread count
struct MessageRequestsButton: View {
  @Environment(AppState.self) private var appState
  @State private var isShowingRequests = false
  @State private var pendingCatbirdCount = 0
  @State private var countGeneration = UUID()
  
  private var requestsCount: Int {
    appState.chatManager.messageRequestsCount + pendingCatbirdCount
  }
  
  private var unreadRequestsCount: Int {
    appState.chatManager.unreadMessageRequestsCount + pendingCatbirdCount
  }
  
  var body: some View {
    Button {
      self.isShowingRequests = true
    } label: {
      ZStack {
        Image(systemName: "tray")
          .catbirdSymbol(.compact)
        
        if requestsCount > 0 {
          // Badge for total requests count
          CatbirdNewCount(count: requestsCount, isNew: unreadRequestsCount > 0)
            .offset(x: 12, y: -8)
        }
      }
    }
    .accessibilityLabel(
      requestsCount == 0
        ? Text("Message requests", comment: "Accessibility label for message requests button when there are no pending requests")
        : Text("Message requests, \(requestsCount) pending", comment: "Accessibility label for message requests button (%lld = pending request count)")
    )
    .accessibilityIdentifier("messageRequests.open")
    .modifier(MessageRequestSheet(isPresented: $isShowingRequests, onDismiss: {
      Task { await refreshCatbirdCount() }
    }, sheetContent: {
      UnifiedMessageRequestsView()
    }))
    .task(id: appState.userDID) {
      isShowingRequests = false
      pendingCatbirdCount = 0
      await appState.stateInvalidationBus.withMLSConversationListChanges(bufferingPolicy: .unbounded) { changes in
        await refreshCatbirdCount()
        for await _ in changes {
          guard !Task.isCancelled else { return }
          await refreshCatbirdCount()
        }
      }
    }
  }

  @MainActor
  private func refreshCatbirdCount() async {
    let generation = UUID()
    countGeneration = generation
    let userDID = appState.userDID
    guard appState.isMLSRuntimeAllowed,
          let coordinator = await appState.getOrOpenMLSCoordinator(),
          !coordinator.isClosedForSession else {
      pendingCatbirdCount = 0
      return
    }
    do {
      let incoming = try await coordinator.listRequests(consentFilter: "incomingPending")
      guard !Task.isCancelled, countGeneration == generation, appState.userDID == userDID,
            appState.mlsCoordinator === coordinator, !coordinator.isClosedForSession else { return }
      pendingCatbirdCount = incoming.count
      // Every listed chat that is not among the incoming requests opens without waiting on
      // the request gate.
      let requestIDs = Set(incoming.flatMap { [$0.conversationId, $0.requestId] })
      for conversation in appState.mlsConversations where !requestIDs.contains(conversation.id) {
        MLSRequestClassificationStore.shared.recordNotIncomingRequest(conversation.id, accountDID: userDID)
      }
    } catch {
      // Keep the last known badge; the Inbox shows actionable load failures.
    }
  }
}

/// Pinned inbox row surfacing pending Bluesky + encrypted message requests at the
/// top of the conversation list whenever at least one request is waiting.
struct MessageRequestsInboxRow: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @State private var isShowingRequests = false
  @State private var pendingCatbirdCount = 0
  @State private var countGeneration = UUID()

  private var requestsCount: Int {
    appState.chatManager.messageRequestsCount + pendingCatbirdCount
  }

  private var hasUnreadEmphasis: Bool {
    appState.chatManager.unreadMessageRequestsCount + pendingCatbirdCount > 0
  }

  var body: some View {
    Group {
      if requestsCount > 0 {
        Button {
          isShowingRequests = true
        } label: {
          HStack(spacing: Space.md) {
            CatbirdKindMark(systemImage: "tray.full.fill", hue: .slate)

            VStack(alignment: .leading, spacing: Space.hairline) {
              Text("Message Requests (\(requestsCount))", comment: "Pinned row at top of Messages inbox showing total pending requests")
                .appFont(AppTextRole.body.weight(.semibold))
                .foregroundStyle(theme.text(.primary))
              Text(
                requestsCount == 1
                  ? "1 pending request to review"
                  : "\(requestsCount) pending requests to review",
                comment: "Subtitle under pinned Message Requests row in inbox"
              )
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
            }

            Spacer(minLength: Space.sm)

            CatbirdNewCount(count: requestsCount, isNew: hasUnreadEmphasis)

            Image(systemName: "chevron.right")
              .catbirdSymbol(.inline, weight: .semibold)
              .foregroundStyle(theme.text(.tertiary))
              .accessibilityHidden(true)
          }
          .frame(minHeight: ControlHeight.minHitTarget)
          .padding(.vertical, Space.xs)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("messageRequests.inboxRow")
      }
    }
    .modifier(MessageRequestSheet(isPresented: $isShowingRequests, onDismiss: {
      Task { await refreshCatbirdCount() }
    }, sheetContent: {
      UnifiedMessageRequestsView()
    }))
    .task(id: appState.userDID) {
      isShowingRequests = false
      pendingCatbirdCount = 0
      await appState.stateInvalidationBus.withMLSConversationListChanges(bufferingPolicy: .unbounded) { changes in
        await refreshCatbirdCount()
        for await _ in changes {
          guard !Task.isCancelled else { return }
          await refreshCatbirdCount()
        }
      }
    }
  }

  @MainActor
  private func refreshCatbirdCount() async {
    let generation = UUID()
    countGeneration = generation
    let userDID = appState.userDID
    guard appState.isMLSRuntimeAllowed,
          let coordinator = await appState.getOrOpenMLSCoordinator(),
          !coordinator.isClosedForSession else {
      pendingCatbirdCount = 0
      return
    }
    do {
      let incoming = try await coordinator.listRequests(consentFilter: "incomingPending")
      guard !Task.isCancelled, countGeneration == generation, appState.userDID == userDID,
            appState.mlsCoordinator === coordinator, !coordinator.isClosedForSession else { return }
      pendingCatbirdCount = incoming.count
    } catch {
      // Keep last known count on transient read error.
    }
  }
}

#if DEBUG
#Preview("ChatToolbarMenu") {
  NavigationStack {
    Text("Chat")
      .toolbar {
        #if os(iOS)
        ToolbarItem(placement: .topBarTrailing) {
          ChatToolbarMenu()
        }
        #else
        ToolbarItem(placement: .automatic) {
          ChatToolbarMenu()
        }
        #endif
      }
  }
  .previewWithAuthenticatedState()
}
#endif
