#if os(macOS)
import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI

// MARK: - macOS Chat Sidebar

/// Unified conversation list pane for macOS. Shows both Bluesky DM and MLS
/// conversations sorted by last activity, with inline search, message requests,
/// and right-click context menus.
struct MacOSChatSidebar: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Bindable var coordinator: UnifiedChatCoordinator
  let mlsController: MLSUnifiedListController
  @Binding var selectedConvoId: String?
  @Binding var searchText: String

  var onNewConversation: () -> Void = {}
  var onRefresh: () -> Void = {}
  var onOpenMLSConversationInfo: (String) -> Void = { _ in }
  var onMLSError: (String) -> Void = { _ in }
  @State private var deviceApproval = DeviceApprovalModel()
  @State private var preselectedRecipient: NewConversationRecipient?
  @State private var pendingLeaveConfirmation: LeaveConfirmation?
  @State private var dismissedSpacesNoticeKey: String?

  private enum LeaveConfirmation: Identifiable {
    case bluesky(ChatBskyConvoDefs.ConvoView, isOwnedGroup: Bool)
    case mls(MLSConversationModel)
    case mlsDeleteForMe(MLSConversationModel, targetDID: String)

    var id: String {
      switch self {
      case .bluesky(let convo, _): return "bsky:\(convo.id)"
      case .mls(let convo): return "mls:\(convo.conversationID)"
      case .mlsDeleteForMe(let convo, _): return "mls-delete:\(convo.conversationID)"
      }
    }

    var title: String {
      switch self {
      case .bluesky(_, let isOwnedGroup):
        return isOwnedGroup
          ? String(localized: "Lock & Leave Group?", comment: "Confirmation alert title for macOS Bluesky group owner leaving")
          : String(localized: "Leave Conversation?", comment: "Confirmation alert title for leaving a Bluesky DM on macOS")
      case .mls:
        return String(localized: "Leave Encrypted Chat?", comment: "Confirmation alert title for leaving an encrypted chat on macOS")
      case .mlsDeleteForMe:
        return String(localized: "Delete Conversation for Me?", comment: "Confirmation alert title for local deletion of an encrypted conversation on macOS")
      }
    }

    var confirmButtonTitle: String {
      switch self {
      case .bluesky(_, let isOwnedGroup):
        return isOwnedGroup
          ? String(localized: "Lock & Leave", comment: "Destructive action locking and leaving a Bluesky group on macOS")
          : String(localized: "Leave", comment: "Destructive action leaving a Bluesky conversation on macOS")
      case .mls:
        return String(localized: "Leave", comment: "Destructive action leaving an encrypted conversation on macOS")
      case .mlsDeleteForMe:
        return String(localized: "Delete for Me", comment: "Destructive action deleting an encrypted conversation locally on macOS")
      }
    }

    var message: String {
      switch self {
      case .bluesky(_, let isOwnedGroup):
        return isOwnedGroup
          ? String(localized: "As the owner, you must lock this group before leaving. Your messages will be deleted for you, but not for the other participants.", comment: "Confirmation message for macOS Bluesky group owner leaving")
          : String(localized: "The conversation will be removed from your list. Your messages will be deleted for you, but not for the other participants.", comment: "Confirmation message for leaving a Bluesky DM on macOS")
      case .mls:
        return String(localized: "You will stop receiving new encrypted messages in this conversation on this account.", comment: "Confirmation message for leaving an encrypted conversation on macOS")
      case .mlsDeleteForMe:
        return String(localized: "This will remove the conversation and its message history from this device only. You will not leave the conversation, and other participants will not be affected. This cannot be undone.", comment: "Confirmation message explaining local-only deletion of an encrypted conversation on macOS")
      }
    }
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSChatSidebar")

  private var filteredUnifiedConversations: [UnifiedConversation] {
    coordinator.conversations.filter {
      $0.matchesSearch(searchText, currentUserDID: appState.userDID)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      sidebarHeader
      CatbirdHairline(extent: .fullWidth)

      List(selection: $selectedConvoId) {
        if !searchText.isEmpty {
          searchResultsContent
        } else {
          if appState.isMLSRuntimeAllowed,
             let eligibility = appState.spacesEligibility,
             !eligibility.eligible,
             !isSpacesNoticeDismissed(for: eligibility) {
            Section {
              MLSSpacesNoticeCard(
                eligibility: eligibility,
                onReauthorizeScopes: { present in
                  await appState.reauthorizeSpacesForMLS(present: present)
                },
                onTurnOffEncryptedChat: {
                  do {
                    try await appState.optOutOfMLSChat()
                    return nil
                  } catch {
                    return ChatFailureMessage.text(for: error, context: .turnOffEncryptedChat)
                  }
                },
                onDismiss: {
                  dismissSpacesNotice(for: eligibility)
                }
              )
              .listRowSeparator(.hidden)
              .listRowBackground(Color.clear)
            }
          }
          if appState.isMLSRuntimeAllowed, deviceApproval.copy != nil {
            Section {
              DeviceApprovalCard(model: deviceApproval)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
          }
          if case .partialFailure(let message) = coordinator.inboxLoadStatus {
            Section {
              CatbirdNotice(
                tone: .warning,
                title: Text(
                  "Encrypted Chats Unavailable",
                  comment: "Inline banner title when encrypted chats failed to load while Bluesky DMs remain visible"
                ),
                message: Text(verbatim: message),
                actionTitle: Text(
                  "Retry",
                  comment: "Retry button on inline encrypted chat load failure banner"
                )
              ) {
                onRefresh()
              }
              .listRowSeparator(.hidden)
              .listRowBackground(Color.clear)
            }
          }
          conversationListContent
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(theme.surface(.canvas))
      .modifier(DeviceApprovalTracking(model: deviceApproval))
      .onChange(of: searchText) { _, newValue in
        appState.chatManager.searchLocal(searchTerm: newValue, currentUserDID: appState.userDID)
      }
      .overlay {
        if searchText.isEmpty {
          switch coordinator.inboxLoadStatus {
          case .loading:
            ProgressView()
          case .fullFailure(let message):
            ContentUnavailableView {
              Label("Couldn’t Load Messages", systemImage: "wifi.exclamationmark")
            } description: {
              Text(verbatim: message)
            } actions: {
              Button("Try Again") {
                onRefresh()
              }
              .buttonStyle(.catbird(.primary, size: .sm))
            }
          case .empty:
            ContentUnavailableView {
              Label("No Conversations", systemImage: "bubble.left.and.bubble.right")
            } description: {
              Text("Start a conversation to see it here.")
            } actions: {
              Button("New Conversation") {
                onNewConversation()
              }
              .buttonStyle(.catbird(.primary, size: .sm))
            }
          case .partialFailure, .ready:
            EmptyView()
          }
        }
      }
    }
    .background(theme.surface(.canvas))
    .sheet(item: $preselectedRecipient) { recipient in
      PlatformAgeProtectedContent(operation: .directMessaging) {
        NewConversationView(preselectedRecipient: recipient)
      }
      .frame(minWidth: 460, minHeight: 500)
    }
    .alert(
      pendingLeaveConfirmation?.title ?? "",
      isPresented: Binding(
        get: { pendingLeaveConfirmation != nil },
        set: { if !$0 { pendingLeaveConfirmation = nil } }
      ),
      presenting: pendingLeaveConfirmation
    ) { confirmation in
      Button("Cancel", role: .cancel) {
        pendingLeaveConfirmation = nil
      }
      Button(confirmation.confirmButtonTitle, role: .destructive) {
        pendingLeaveConfirmation = nil
        performLeave(confirmation)
      }
    } message: { confirmation in
      Text(confirmation.message)
    }
  }

  // MARK: - Column Header & Search

  private var sidebarHeader: some View {
    VStack(spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Text("Messages")
          .appFont(AppTextRole.headline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))

        Spacer(minLength: Space.xs)

        MessageRequestsButton()
          .help(Text("Message Requests", comment: "Tooltip for Message Requests button in macOS chat sidebar."))

        CatbirdIconButton(
          systemImage: "arrow.clockwise",
          label: Text("Refresh Conversations", comment: "Accessibility label for refreshing macOS chat conversations."),
          kind: .quiet,
          size: .sm
        ) {
          onRefresh()
        }
        .help(Text("Refresh Conversations (⌘R)", comment: "Tooltip for refresh button in macOS chat sidebar."))

        CatbirdIconButton(
          systemImage: "square.and.pencil",
          label: Text("New Conversation", comment: "Accessibility label for starting a new conversation on macOS."),
          kind: .quiet,
          size: .sm
        ) {
          onNewConversation()
        }
        .help(Text("New Conversation (⌘⇧N)", comment: "Tooltip for new conversation button in macOS chat sidebar."))
      }

      HStack(spacing: Space.xs) {
        Image(systemName: "magnifyingglass")
          .catbirdSymbol(.inline)
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)

        TextField(
          "",
          text: $searchText,
          prompt: Text("Filter conversations…", comment: "Search placeholder in macOS chat conversation list.")
        )
        .textFieldStyle(.plain)
        .appFont(AppTextRole.subheadline)

        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .catbirdSymbol(.inline)
              .foregroundStyle(theme.text(.tertiary))
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(Text("Clear search", comment: "Accessibility label for clearing chat search on macOS."))
        }
      }
      .padding(.leading, Space.sm)
      .padding(.trailing, searchText.isEmpty ? Space.sm : 0)
      .frame(minHeight: ControlHeight.minHitTarget)
      .catbirdCard(.embed, radius: .sm)
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
  }

  // MARK: - Conversation List

  @ViewBuilder
  private var conversationListContent: some View {
    MessageRequestsInboxRow()
      .listRowBackground(Color.clear)

    if coordinator.shouldShowLabyrinthBackupBanner {
      LabyrinthBackupInlineBanner(
        userDID: appState.userDID,
        onConfiguredOrDismissed: {
          coordinator.isLabyrinthBackupConfiguredOrDismissed = true
        }
      )
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
    }

    ForEach(coordinator.conversations) { item in
      MacOSUnifiedConversationRow(item: item, currentUserDID: appState.userDID)
        .tag(item.id)
        .listRowBackground(selectedConvoId == item.id ? theme.surface(.elevated) : Color.clear)
        .contextMenu {
          conversationContextMenu(for: item)
        }
    }

    if shouldShowPagination {
      ProgressView()
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.sm)
        .listRowBackground(Color.clear)
        .onAppear {
          Task {
            await appState.chatManager.loadConversations(refresh: false)
          }
        }
    }
  }

  // MARK: - Search Results

  @ViewBuilder
  private var searchResultsContent: some View {
    if !appState.chatManager.filteredProfiles.isEmpty {
      Section("Contacts") {
        ForEach(appState.chatManager.filteredProfiles, id: \.did) { profile in
          Button {
            startConversation(with: profile)
          } label: {
            HStack(spacing: Space.sm) {
              CatbirdAvatar(
                url: profile.avatar.flatMap { URL(string: $0.description) },
                displayName: profile.displayName,
                handle: profile.handle.description,
                size: AvatarSize.sm,
                did: profile.did.didString()
              )
              VStack(alignment: .leading, spacing: Space.hairline) {
                HStack(spacing: Space.xs) {
                  Text(verbatim: profile.displayName.macOSNonEmpty ?? profile.handle.description)
                    .appFont(AppTextRole.body)
                    .foregroundStyle(theme.text(.primary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                  if let badgeKind = VerificationBadge.kind(
                    for: profile.verification,
                    did: profile.did
                  ) {
                    VerificationBadgeView(kind: badgeKind)
                      .appFont(AppTextRole.caption)
                  }
                }
                Text(verbatim: "@\(profile.handle.description)")
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(theme.text(.secondary))
                  .lineLimit(1)
              }
              Spacer(minLength: 0)
            }
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .listRowBackground(Color.clear)
        }
      }
    }

    if !filteredUnifiedConversations.isEmpty {
      Section("Conversations") {
        ForEach(filteredUnifiedConversations) { item in
          MacOSUnifiedConversationRow(
            item: item,
            currentUserDID: appState.userDID
          )
          .tag(item.id)
          .listRowBackground(selectedConvoId == item.id ? theme.surface(.elevated) : Color.clear)
          .contextMenu {
            conversationContextMenu(for: item)
          }
        }
      }
    }

    if appState.chatManager.filteredProfiles.isEmpty && filteredUnifiedConversations.isEmpty {
      Text("No matching conversations or contacts")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .padding(.vertical, Space.md)
        .listRowBackground(Color.clear)
    }
  }

  // MARK: - Context Menus

  @ViewBuilder
  private func conversationContextMenu(for item: UnifiedConversation) -> some View {
    switch item {
    case .bluesky(let convo):
      Button("Mark as Read") {
        Task { await appState.chatManager.markConversationAsRead(convoId: convo.id) }
      }
      if convo.muted {
        Button("Unmute") {
          Task { await appState.chatManager.unmuteConversation(convoId: convo.id) }
        }
      } else {
        Button("Mute") {
          Task { await appState.chatManager.muteConversation(convoId: convo.id) }
        }
      }
      Divider()
      let isOwnedGroup = convo.isOwnedGroupConversation(currentUserDID: appState.userDID)
      Button(isOwnedGroup ? "Lock & Leave Group…" : "Leave Conversation…", role: .destructive) {
        pendingLeaveConfirmation = .bluesky(convo, isOwnedGroup: isOwnedGroup)
      }

    case .mls(let convo, _, let unreadCount, _, _, _):
      Button("Mark as Read") {
        markMLSConversationAsRead(convo)
      }
      .disabled(unreadCount == 0)

      if convo.isMuted {
        Button("Unmute") {
          mlsController.toggleMute(convo, appState: appState, coordinator: coordinator)
        }
      } else {
        Button("Mute") {
          mlsController.toggleMute(convo, appState: appState, coordinator: coordinator)
        }
      }

      Divider()

      Button("Chat Info") {
        onOpenMLSConversationInfo(convo.conversationID)
      }

      Divider()

      Button("Delete for Me…", role: .destructive) {
        pendingLeaveConfirmation = .mlsDeleteForMe(convo, targetDID: appState.userDID)
      }

      Button("Leave Conversation…", role: .destructive) {
        pendingLeaveConfirmation = .mls(convo)
      }
    }
  }

  // MARK: - Helpers

  private var shouldShowPagination: Bool {
    !appState.chatManager.acceptedConversations.isEmpty
      && appState.chatManager.conversationsCursor != nil
      && !appState.chatManager.loadingConversations
  }

  private func startConversation(with profile: ChatBskyActorDefs.ProfileViewBasic) {
    let targetDID = profile.did.didString()
    let viewerDID = appState.userDID
    let recipient = NewConversationRecipient(
      did: targetDID,
      handle: profile.handle.description,
      displayName: profile.displayName,
      avatarURL: profile.finalAvatarURL()
    )
    Task { @MainActor in
      let existingBluesky = await appState.chatManager.existingProfileConversation(
        with: targetDID,
        expectedViewerDID: viewerDID
      )
      let existingEncrypted = await ExistingConversationFinder.encryptedDirect(
        with: targetDID,
        appState: appState
      )
      guard appState.userDID == viewerDID else { return }

      let destination = ChatEntryRouter.destination(
        for: recipient,
        bluesky: ExistingConversationFinder.blueskyDirect(existingBluesky),
        encrypted: existingEncrypted
      )
      searchText = ""
      switch destination {
      case .bluesky(let convoID):
        selectedConvoId = convoID
      case .encrypted(let convoID):
        ExistingConversationFinder.revealIfHidden(convoID, accountDID: viewerDID)
        selectedConvoId = convoID
      case .newConversation(let newRecipient):
        preselectedRecipient = newRecipient
      }
    }
  }

  private func performLeave(_ confirmation: LeaveConfirmation) {
    switch confirmation {
    case .bluesky(let convo, let isOwnedGroup):
      Task {
        let didLeave: Bool
        if isOwnedGroup {
          didLeave = await appState.chatManager.lockAndLeaveConversation(convoId: convo.id)
        } else {
          didLeave = await appState.chatManager.leaveConversation(convoId: convo.id) == .success
        }
        guard didLeave else { return }
        await MainActor.run {
          if selectedConvoId == convo.id {
            selectedConvoId = nil
          }
        }
      }
    case .mls(let convo):
      leaveMLSConversation(convo)
    case .mlsDeleteForMe(let convo, let targetDID):
      if mlsController.deleteForMe(
        convo,
        targetDID: targetDID,
        appState: appState,
        coordinator: coordinator
      ), selectedConvoId == convo.conversationID {
        selectedConvoId = nil
      }
    }
  }

  private func spacesNoticeKey(for eligibility: SpacesEligibilityStatus) -> String {
    let reason: String
    switch eligibility.reason {
    case .pdsDoesNotSupportSpaces: reason = "unsupportedPDS"
    case .missingOAuthScopes: reason = "missingScopes"
    case .available: reason = "available"
    }
    return "mls.spacesNoticeDismissed.\(appState.userDID.lowercased()).\(reason)"
  }

  private func isSpacesNoticeDismissed(for eligibility: SpacesEligibilityStatus) -> Bool {
    let key = spacesNoticeKey(for: eligibility)
    return dismissedSpacesNoticeKey == key || UserDefaults.standard.bool(forKey: key)
  }

  private func dismissSpacesNotice(for eligibility: SpacesEligibilityStatus) {
    let key = spacesNoticeKey(for: eligibility)
    dismissedSpacesNoticeKey = key
    UserDefaults.standard.set(true, forKey: key)
  }

  private func markMLSConversationAsRead(_ conversation: MLSConversationModel) {
    Task {
      if let errorMessage = await mlsController.markAsRead(
        conversation,
        appState: appState,
        coordinator: coordinator
      ) {
        onMLSError(errorMessage)
      }
    }
  }

  private func leaveMLSConversation(_ conversation: MLSConversationModel) {
    Task {
      let outcome = await mlsController.leave(
        conversation,
        appState: appState,
        coordinator: coordinator
      )
      switch outcome {
      case .succeeded:
        if selectedConvoId == conversation.conversationID {
          selectedConvoId = nil
        }
      case .ignoredAccountSwitch:
        break
      case .failed(let errorMessage):
        onMLSError(errorMessage)
      }
    }
  }
}
#endif
