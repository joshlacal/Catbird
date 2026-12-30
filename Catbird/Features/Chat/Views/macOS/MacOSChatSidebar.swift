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
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Bindable var session: ChatTabSessionController

  var onNewConversation: () -> Void = {}
  var onRefresh: () -> Void = {}
  var onOpenMLSConversationInfo: (String) -> Void = { _ in }
  var onMLSError: (String) -> Void = { _ in }
  @State private var deviceApproval = DeviceApprovalModel()
  @State private var preselectedRecipient: NewConversationRecipient?
    @State private var inboxPrompt: ChatInboxPrompt?

  private var coordinator: UnifiedChatCoordinator {
    session.coordinator
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSChatSidebar")

  var body: some View {
    VStack(spacing: 0) {
      sidebarHeader
      CatbirdHairline(extent: .fullWidth)

      List(selection: $session.selectedConvoId) {
        if !session.searchText.isEmpty {
          searchResultsContent
        } else {
            ChatInboxNoticeBanners(
              session: session,
              deviceApproval: deviceApproval,
              onRetryPartialFailure: onRefresh
            )
          conversationListContent
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(theme.surface(.canvas))
        .modifier(DeviceApprovalTracking(model: deviceApproval, handlesDevicesRoute: true))
      .onChange(of: session.searchText) { _, newValue in
        appState.chatManager.searchLocal(searchTerm: newValue, currentUserDID: appState.userDID)
      }
      .overlay {
          if session.searchText.isEmpty {
            if isFilteredEmpty {
              filteredEmptyState
            } else if statePlacement == .overlay {
              inboxState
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
        inboxPrompt?.title ?? "",
        isPresented: Binding(
          get: { inboxPrompt != nil },
          set: { if !$0 { inboxPrompt = nil } }
        ),
        presenting: inboxPrompt
      ) { prompt in
        switch prompt.kind {
        case .confirmLeaveBluesky, .confirmDeleteMLSForMe, .confirmLeaveMLS:
          Button(prompt.cancelButtonTitle, role: .cancel) {
            inboxPrompt = nil
          }
          Button(prompt.confirmButtonTitle, role: .destructive) {
            inboxPrompt = nil
            performPromptAction(prompt)
          }
        case .status:
          Button(prompt.cancelButtonTitle, role: .cancel) {
            inboxPrompt = nil
          }
        }
      } message: { prompt in
        Text(verbatim: prompt.message)
      }
  }

    // MARK: - Loading, Empty & Failure

    private var statePlacement: ChatInboxStatePlacement {
      let notices = ChatInboxNotice.visible(appState: appState, session: session, deviceApproval: deviceApproval)
      return .of(coordinator.inboxLoadStatus, hasNotices: !notices.isEmpty)
    }

    private var isFilteredEmpty: Bool {
      let partitions = session.filteredPartitions()
      return session.effectiveFilter != .all
        && !coordinator.conversations.isEmpty
        && partitions.pinned.isEmpty
        && partitions.unpinned.isEmpty
    }

    private var filteredEmptyState: some View {
      let filter = session.effectiveFilter
      return ContentUnavailableView {
        Label {
          Text(filter.emptyStateTitle)
        } icon: {
          Image(systemName: filter.emptyStateSystemImage)
        }
      } description: {
        Text(filter.emptyStateMessage)
      } actions: {
        Button("Show All Chats") {
          Motion.withAnimation(MotionIntent.instant, reduceMotion: reduceMotion) {
            session.activeFilter = .all
          }
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
        .accessibilityIdentifier("chat.inbox.showAllChats")
      }
    }

    private var inboxState: some View {
      MacOSChatInboxStateView(
        status: coordinator.inboxLoadStatus, onRefresh: onRefresh, onNewConversation: onNewConversation)
    }

  // MARK: - Column Header & Search

  private var sidebarHeader: some View {
    VStack(spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Text("Messages")
          .appFont(AppTextRole.headline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))

        Spacer(minLength: Space.xs)

          MessageRequestsButton().buttonStyle(.catbirdIcon(.quiet, size: .sm))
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
          text: $session.searchText,
          prompt: Text("Filter conversations…", comment: "Search placeholder in macOS chat conversation list.")
        )
        .textFieldStyle(.plain)
        .appFont(AppTextRole.subheadline)

        if !session.searchText.isEmpty {
          Button {
            session.searchText = ""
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
      .padding(.trailing, session.searchText.isEmpty ? Space.sm : 0)
      .frame(minHeight: ControlHeight.minHitTarget)
      .catbirdCard(.embed, radius: .sm)

      if session.searchText.isEmpty && (!coordinator.conversations.isEmpty || session.effectiveFilter != .all) {
        ChatInboxFilterStrip(
          filters: session.availableFilters,
          selectedFilter: $session.activeFilter,
          chipSize: .sm,
          horizontalPadding: 0
        )
      }
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
  }

  // MARK: - Conversation List

  @ViewBuilder
  private var conversationListContent: some View {
    let partitions = session.filteredPartitions()

    if !partitions.pinned.isEmpty {
      Section {
        ForEach(partitions.pinned) { item in
          sidebarConversationRow(for: item)
        }
      } header: {
        ChatInboxPinnedSectionHeader()
          .padding(.vertical, Space.xs)
      }
    }

    Section {
      if session.effectiveFilter == .all {
        MessageRequestsInboxRow()
          .listRowBackground(Color.clear)
      }

      if statePlacement == .row {
        inboxState.modifier(ChatInboxStateRowStyle())
      }

      ForEach(partitions.unpinned) { item in
        sidebarConversationRow(for: item)
      }

      if session.effectiveFilter == .all && session.shouldShowPagination(for: appState.chatManager) {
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
  }

  private func sidebarConversationRow(for item: UnifiedConversation) -> some View {
    MacOSUnifiedConversationRow(
      item: item,
      currentUserDID: appState.userDID,
      isPinned: coordinator.isPinned(item.id),
      isManuallyUnread: coordinator.isManuallyUnread(item.id)
    )
    .tag(item.id)
    .listRowBackground(session.selectedConvoId == item.id ? theme.surface(.elevated) : Color.clear)
    .contextMenu {
      conversationContextMenu(for: item)
    }
  }

  // MARK: - Search Results

  @ViewBuilder
  private var searchResultsContent: some View {
      ChatInboxSearchSections(
        session: session,
        contactRow: { profile, isDisabled in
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
                if isDisabled {
                  Text("Can’t be messaged")
                    .appFont(AppTextRole.caption)
                    .foregroundStyle(theme.text(.secondary))
                }
              }
              Spacer(minLength: 0)
            }
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(isDisabled)
          .opacity(isDisabled ? 0.5 : 1)
          .listRowBackground(Color.clear)
        },
        conversationRow: { item in
          sidebarConversationRow(for: item)
        },
        emptyResults: {
          Text("No matching conversations or contacts")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .padding(.vertical, Space.md)
            .listRowBackground(Color.clear)
      }
      )
  }

  // MARK: - Context Menus

  @ViewBuilder
  private func conversationContextMenu(for item: UnifiedConversation) -> some View {
    let isPinned = coordinator.isPinned(item.id)
    let isEffectivelyUnread = coordinator.isEffectivelyUnread(item)

    switch item {
    case .bluesky(let convo):
      Button(isEffectivelyUnread ? "Mark as Read" : "Mark as Unread") {
        Task { await session.toggleBlueskyReadState(convo, appState: appState) }
      }
      Button(isPinned ? "Unpin" : "Pin") {
        togglePin(conversationID: convo.id)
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
        inboxPrompt = .leaveBluesky(convo, isOwnedGroup: isOwnedGroup)
      }

    case .mls(let convo, _, let unreadCount, _, _, _):
      Button(isEffectivelyUnread ? "Mark as Read" : "Mark as Unread") {
        toggleMLSReadState(convo, unreadCount: unreadCount)
      }
      Button(isPinned ? "Unpin" : "Pin") {
        togglePin(conversationID: convo.conversationID)
      }

      if convo.isMuted {
        Button("Unmute") {
          session.toggleMLSMute(convo, appState: appState)
        }
      } else {
        Button("Mute") {
          session.toggleMLSMute(convo, appState: appState)
        }
      }

      Divider()

      Button("Chat Info") {
        onOpenMLSConversationInfo(convo.conversationID)
      }

      Divider()

      Button("Delete for Me…", role: .destructive) {
        inboxPrompt = .deleteMLSForMe(convo, targetDID: appState.userDID)
      }

      Button("Leave Conversation…", role: .destructive) {
        inboxPrompt = .leaveMLS(convo)
      }
    }
  }

  // MARK: - Helpers

  private func startConversation(with profile: ChatBskyActorDefs.ProfileViewBasic) {
    Task { @MainActor in
      let outcome = await session.resolveContactRoute(for: profile, appState: appState)
      switch outcome {
      case .openConversation(let convoID):
        session.selectedConvoId = convoID
      case .startNewConversation(let newRecipient):
        preselectedRecipient = newRecipient
      case .blockedDisabled, .ignoredAccountSwitch:
        break
      }
    }
  }

    private func performPromptAction(_ prompt: ChatInboxPrompt) {
      switch prompt.kind {
      case .confirmLeaveBluesky(let convo, let isOwnedGroup):
        Task {
          await session.leaveBlueskyConversation(
            convo,
            isOwnedGroup: isOwnedGroup,
            appState: appState
          )
        }
      case .confirmLeaveMLS(let convo):
        leaveMLSConversation(convo)
      case .confirmDeleteMLSForMe(let convo, let targetDID):
        session.deleteMLSConversationForMe(convo, targetDID: targetDID, appState: appState)
      case .status:
        break
      }
    }

  private func togglePin(conversationID: String) {
    let result = session.togglePin(conversationID: conversationID, appState: appState)
    if case .limitReached(let max) = result {
      inboxPrompt = .pinLimitReached(max: max)
    }
  }

  private func toggleMLSReadState(_ conversation: MLSConversationModel, unreadCount: Int) {
    Task {
      if let errorMessage = await session.toggleMLSReadState(
        conversation,
        unreadCount: unreadCount,
        appState: appState
      ) {
        onMLSError(errorMessage)
      }
    }
  }

  private func leaveMLSConversation(_ conversation: MLSConversationModel) {
    Task {
      let outcome = await session.leaveMLSConversation(conversation, appState: appState)
      if case .failed(let errorMessage) = outcome {
        onMLSError(errorMessage)
      }
    }
  }
}
#endif
