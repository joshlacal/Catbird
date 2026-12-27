import CatbirdMLSCore
import Petrel
import SwiftUI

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
    if self.appState.isMLSRuntimeAllowed, self.appState.isCatbirdAccountRestricted {
      Section {
        CatbirdAccountRestrictedNotice()
          .modifier(ChatInboxNoticeRowStyle(appState: self.appState))
      }
    }

    if self.coordinator.shouldShowLabyrinthBackupBanner {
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

    if self.appState.isMLSRuntimeAllowed,
      let eligibility = self.appState.spacesEligibility,
      !eligibility.eligible,
      !self.session.isSpacesNoticeDismissed(for: eligibility, userDID: self.appState.userDID)
    {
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

    if self.appState.isMLSRuntimeAllowed, self.deviceApproval.hasVisibleBanner {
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

// MARK: - Shared Inbox Search Sections

/// Shared Contacts and Conversations search result sections for iOS and macOS chat inboxes.
struct ChatInboxSearchSections<ContactRow: View, ConversationRow: View, EmptyResults: View>: View {
  @Environment(AppState.self) private var appState

  let session: ChatTabSessionController
  let usesSettingsSectionStyle: Bool
  @ViewBuilder let contactRow: (ChatBskyActorDefs.ProfileViewBasic, Bool) -> ContactRow
  @ViewBuilder let conversationRow: (UnifiedConversation) -> ConversationRow
  @ViewBuilder let emptyResults: () -> EmptyResults

  init(
    session: ChatTabSessionController,
    usesSettingsSectionStyle: Bool = false,
    @ViewBuilder contactRow: @escaping (ChatBskyActorDefs.ProfileViewBasic, Bool) -> ContactRow,
    @ViewBuilder conversationRow: @escaping (UnifiedConversation) -> ConversationRow,
    @ViewBuilder emptyResults: @escaping () -> EmptyResults = { EmptyView() }
  ) {
    self.session = session
    self.usesSettingsSectionStyle = usesSettingsSectionStyle
    self.contactRow = contactRow
    self.conversationRow = conversationRow
    self.emptyResults = emptyResults
  }

  var body: some View {
    let filteredProfiles = self.appState.chatManager.filteredProfiles
    let filteredConversations = self.session.filteredUnifiedConversations(
      currentUserDID: self.appState.userDID
    )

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

    if filteredProfiles.isEmpty && filteredConversations.isEmpty {
      self.emptyResults()
    }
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
