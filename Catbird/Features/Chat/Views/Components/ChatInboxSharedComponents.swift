import CatbirdMLSCore
import Petrel
import SwiftUI

// MARK: - Which Notices Show

/// A notice above the inbox's conversations, in the order shown.
enum ChatInboxNotice: CaseIterable {
  case accountRestricted, historyBackup, spacesUnavailable, deviceApproval, chatsUnavailable

  /// The one answer to which notices are on screen. The banners are drawn from it, and the
  /// loading, empty and failure states move below them whenever it isn't empty.
  @MainActor
  static func visible(
    appState: AppState, session: ChatTabSessionController, deviceApproval: DeviceApprovalModel
  ) -> [ChatInboxNotice] {
    allCases.filter { notice in
      switch notice {
      case .accountRestricted:
        return appState.isMLSRuntimeAllowed && appState.isCatbirdAccountRestricted
      case .historyBackup:
        return session.coordinator.shouldShowLabyrinthBackupBanner
      case .spacesUnavailable:
        guard appState.isMLSRuntimeAllowed, let eligibility = appState.spacesEligibility else { return false }
        return !eligibility.eligible
          && !session.isSpacesNoticeDismissed(for: eligibility, userDID: appState.userDID)
      case .deviceApproval:
        return appState.isMLSRuntimeAllowed && deviceApproval.hasVisibleBanner
      case .chatsUnavailable:
        if case .partialFailure = session.coordinator.inboxLoadStatus { return true }
        return false
      }
    }
  }
}

/// Where the inbox's loading, empty or full-failure state goes.
enum ChatInboxStatePlacement: Equatable {
  /// There are conversations to show instead.
  case hidden
  /// Centered over the empty list.
  case overlay
  /// A row under the notices, so it never covers one.
  case row

  static func of(_ status: UnifiedChatCoordinator.InboxLoadStatus, hasNotices: Bool) -> Self {
    switch status {
    case .ready, .partialFailure:
      return .hidden
    case .loading, .empty, .fullFailure:
      return hasNotices ? .row : .overlay
    }
  }
}

/// A list row that holds the inbox state under the notices.
struct ChatInboxStateRowStyle: ViewModifier {
  func body(content: Content) -> some View {
    content
      .frame(maxWidth: .infinity)
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
  }
}

/// Compact footer row shown when loading older Bluesky chats fails while pages remain.
struct ChatInboxPaginationFailureRow: View {
  @Environment(\.catbirdTheme) private var theme
  let onRetry: () -> Void

  var body: some View {
    VStack(spacing: Space.sm) {
      Text(
        "Couldn’t load more chats",
        comment: "Inline message when loading older conversations fails"
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(self.theme.text(.secondary))

      Button(
        String(
          localized: "Try Again",
          comment: "Button title to retry loading older conversations"
        ),
        action: self.onRetry
      )
      .buttonStyle(.catbird(.tonal, size: .sm))
      .accessibilityIdentifier("chat.inbox.paginationRetry")
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.md)
    .padding(.horizontal, Space.lg)
  }
}

// MARK: - Shared Inbox Notice Banners

/// Shared inline notice banners for the chat inbox across iOS `ChatConversationListView`
/// and macOS `MacOSChatSidebar`.
struct ChatInboxNoticeBanners: View {
  @Environment(AppState.self) private var appState

  @Bindable var session: ChatTabSessionController
  @Bindable var deviceApproval: DeviceApprovalModel
  let onRetryPartialFailure: () -> Void

  private var coordinator: UnifiedChatCoordinator {
    self.session.coordinator
  }

  var body: some View {
    let notices = ChatInboxNotice.visible(
      appState: self.appState, session: self.session, deviceApproval: self.deviceApproval)

    if notices.contains(.accountRestricted) {
      Section {
        CatbirdAccountRestrictedNotice()
          .modifier(ChatInboxNoticeRowStyle(appState: self.appState))
      }
    }

    if notices.contains(.historyBackup) {
      Section {
        LabyrinthBackupInlineBanner(
          userDID: self.appState.userDID,
          onConfiguredOrDismissed: {
            self.coordinator.isLabyrinthBackupConfiguredOrDismissed = true
          }
        )
        .modifier(ChatInboxBackupBannerRowStyle())
      }
    }

    if notices.contains(.spacesUnavailable), let eligibility = self.appState.spacesEligibility {
      Section {
        MLSSpacesNoticeCard(
          eligibility: eligibility,
          onReauthorizeScopes: { present in
            await self.appState.reauthorizeSpacesForMLS(present: present)
          },
          onTurnOffEncryptedChat: {
            do {
              try await self.appState.optOutOfMLSChat()
              return nil
            } catch {
              return ChatFailureMessage.text(for: error, context: .turnOffEncryptedChat)
            }
          },
          onDismiss: {
            self.session.dismissSpacesNotice(for: eligibility, userDID: self.appState.userDID)
          }
        )
        .modifier(ChatInboxNoticeRowStyle(appState: self.appState))
      }
    }

    if notices.contains(.deviceApproval) {
      Section {
        DeviceApprovalCard(model: self.deviceApproval)
          .modifier(ChatInboxNoticeRowStyle(appState: self.appState))
      }
    }

    if case .partialFailure(let message) = self.coordinator.inboxLoadStatus {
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
          ),
          action: self.onRetryPartialFailure
        )
        .modifier(ChatInboxNoticeRowStyle(appState: self.appState))
      }
    }
  }
}

private struct ChatInboxBackupBannerRowStyle: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.lg, bottom: Space.sm, trailing: Space.lg))
        .listRowBackground(Color.clear)
    #else
      content
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    #endif
  }
}

private struct ChatInboxNoticeRowStyle: ViewModifier {
  let appState: AppState

  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.md, bottom: Space.sm, trailing: Space.md))
        .listRowSeparator(.hidden)
        .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
    #else
      content
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    #endif
  }
}

private struct ChatInboxMessageRowStyle: ViewModifier {
  let appState: AppState

  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
    #else
      content
        .listRowBackground(Color.clear)
    #endif
  }
}

// MARK: - Shared Inbox Search Sections

/// Shared Contacts, Conversations, and Messages search result sections for iOS and macOS chat inboxes.
struct ChatInboxSearchSections<ContactRow: View, ConversationRow: View, EmptyResults: View>: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext

  let session: ChatTabSessionController
  let usesSettingsSectionStyle: Bool
  let onSelectMessage: ((ChatInboxMessageSearchResult) -> Void)?
  @ViewBuilder let contactRow: (ChatBskyActorDefs.ProfileViewBasic, Bool) -> ContactRow
  @ViewBuilder let conversationRow: (UnifiedConversation) -> ConversationRow
  @ViewBuilder let emptyResults: () -> EmptyResults

  init(
    session: ChatTabSessionController,
    usesSettingsSectionStyle: Bool = false,
    onSelectMessage: ((ChatInboxMessageSearchResult) -> Void)? = nil,
    @ViewBuilder contactRow: @escaping (ChatBskyActorDefs.ProfileViewBasic, Bool) -> ContactRow,
    @ViewBuilder conversationRow: @escaping (UnifiedConversation) -> ConversationRow,
    @ViewBuilder emptyResults: @escaping () -> EmptyResults = { EmptyView() }
  ) {
    self.session = session
    self.usesSettingsSectionStyle = usesSettingsSectionStyle
    self.onSelectMessage = onSelectMessage
    self.contactRow = contactRow
    self.conversationRow = conversationRow
    self.emptyResults = emptyResults
  }

  var body: some View {
    let filteredProfiles = self.appState.chatManager.filteredProfiles
    let filteredConversations = self.session.filteredUnifiedConversations(
      currentUserDID: self.appState.userDID
    )
    let matchedMessages = self.session.messageSearchResults

    Group {
      if !filteredProfiles.isEmpty {
        self.section(title: String(localized: "Contacts", comment: "Search section header for matching contacts")) {
          ForEach(filteredProfiles, id: \.did) { profile in
            self.contactRow(profile, self.session.isContactChatDisabled(profile))
          }
        }
      }

      if !filteredConversations.isEmpty {
        self.section(
          title: String(localized: "Conversations", comment: "Search section header for matching conversations")
        ) {
          ForEach(filteredConversations) { item in
            self.conversationRow(item)
          }
        }
      }

      if !matchedMessages.isEmpty {
        let selectionContext = ChatMessageSelectionContext(
          sceneID: self.sceneContext.sceneID,
          accountDID: self.appState.userDID,
          isSceneInvalidated: self.sceneContext.isInvalidated,
          expectedGeneration: self.session.accountSessionGeneration
        )
        self.section(
          title: String(localized: "Messages", comment: "Search section header for matching chat messages")
        ) {
          ForEach(matchedMessages) { result in
            ChatInboxMessageSearchRow(result: result) {
              self.handleSelectMessage(result, capturedContext: selectionContext)
            }
            .modifier(ChatInboxMessageRowStyle(appState: self.appState))
          }
        }
      }

      if filteredProfiles.isEmpty
        && filteredConversations.isEmpty
        && matchedMessages.isEmpty
        && !self.session.isSearchingMessages
      {
        self.emptyResults()
      }
    }
    .task(id: self.session.searchText) {
      await self.session.runInboxMessageSearch(query: self.session.searchText, appState: self.appState)
    }
    .onDisappear {
      if self.session.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        self.session.clearInboxMessageSearch()
      }
    }
  }

  private func handleSelectMessage(
    _ result: ChatInboxMessageSearchResult,
    capturedContext: ChatMessageSelectionContext
  ) {
    guard
      !self.sceneContext.isInvalidated,
      self.sceneContext.sceneID == capturedContext.sceneID,
      self.appState.userDID == capturedContext.accountDID
    else {
      return
    }
    self.session.selectMessageSearchResult(
      result,
      context: capturedContext,
      onSelect: self.onSelectMessage
    )
  }

  @ViewBuilder
  private func section<Content: View>(
    title: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    if self.usesSettingsSectionStyle {
      SettingsSection(title) {
        content()
      }
    } else {
      Section(title) {
        content()
      }
    }
  }
}
