import SwiftUI
import OSLog
import Petrel

#if os(iOS)

// MARK: - Conversation List View

struct ConversationListView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @State private var chatManager: ChatManager
  var searchText: String = ""
  var selectedConvoId: String?
  var onSelectConvo: (String) -> Void
  var onSelectSearchResult: ((ProfileDisplayable) -> Void)?

  private let logger = Logger(subsystem: "blue.catbird", category: "ConversationListView")

  var body: some View {
    List {
      if !searchText.isEmpty {
        searchResultsContent
      } else {
        conversationListContent
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .refreshable {
      logger.debug("Pull-to-refresh triggered on conversation list.")
      await chatManager.loadConversations(refresh: true)
    }
    .overlay {
      loadingOverlay
    }
    .onAppear {
      appState.chatHeartbeatManager.viewAppeared()
    }
    .onDisappear {
      appState.chatHeartbeatManager.viewDisappeared()
    }
  }
  
  // MARK: - View Components
  
  @ViewBuilder
  private var searchResultsContent: some View {
    if !chatManager.filteredProfiles.isEmpty {
      contactsSection
    }
    
    if !chatManager.filteredConversations.isEmpty {
      filteredConversationsSection
    }
    
    if chatManager.filteredProfiles.isEmpty && chatManager.filteredConversations.isEmpty && !searchText.isEmpty {
      noResultsMessage
    }
  }
  
  @ViewBuilder
  private var conversationListContent: some View {
    ForEach(chatManager.acceptedConversations) { convo in
//      NavigationLink(value: convo.id) {
        conversationRowView(for: convo, showMuteOption: true)
//      }
//      .buttonStyle(.plain) // Remove default NavigationLink styling
    }
    
    paginationContent
    emptyStateContent
  }
  
  @ViewBuilder
  private var contactsSection: some View {
    Section("Contacts") {
      ForEach(chatManager.filteredProfiles, id: \.did) { profileBasic in
        contactRowButton(for: profileBasic)
      }
    }
  }
  
  @ViewBuilder
  private var filteredConversationsSection: some View {
    Section("Conversations") {
      ForEach(chatManager.filteredConversations) { convo in
        NavigationLink(value: convo.id) {
          conversationRowView(for: convo, showMuteOption: false)
        }
        .buttonStyle(.plain)
      }
    }
  }
  
  @ViewBuilder
  private var noResultsMessage: some View {
    Text("No matching contacts or conversations")
      .foregroundColor(.secondary)
      .frame(maxWidth: .infinity, alignment: .center)
      .listRowSeparator(.hidden)
      .padding()
      .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
  }
  
  @ViewBuilder
  private var paginationContent: some View {
    let shouldShowLoadMore = !chatManager.acceptedConversations.isEmpty &&
                            chatManager.conversationsCursor != nil &&
                            !chatManager.loadingConversations
    
    let shouldShowProgress = chatManager.loadingConversations &&
                            !chatManager.acceptedConversations.isEmpty
    
    if shouldShowLoadMore {
      ProgressView("Loading more…")
        .frame(maxWidth: .infinity)
        .padding()
        .listRowSeparator(.hidden)
        .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        .onAppear {
          Task {
            logger.debug("Reached end of conversation list, loading more.")
            await chatManager.loadConversations(refresh: false)
          }
        }
    } else if shouldShowProgress {
      ProgressView()
        .frame(maxWidth: .infinity)
        .padding()
        .listRowSeparator(.hidden)
        .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
    }
  }
  
  @ViewBuilder
  private var emptyStateContent: some View {
    if chatManager.acceptedConversations.isEmpty && !chatManager.loadingConversations {
      ContentUnavailableView {
        Label("No Conversations", systemImage: "bubble.left.and.bubble.right")
      } description: {
        emptyStateDescription
      }
      .padding()
      .listRowSeparator(.hidden)
      .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
    }
  }
  
  @ViewBuilder
  private var emptyStateDescription: some View {
    VStack(spacing: DesignTokens.Spacing.sm) {
      Text("You haven't started any chats yet.")
        .designBody()
      if appState.chatManager.messageRequestsCount > 0 {
        Text("Check your message requests above to see if anyone wants to chat with you.")
          .designCaption()
          .foregroundColor(.secondary)
      }
    }
  }
  
  @ViewBuilder
  private var loadingOverlay: some View {
    if chatManager.loadingConversations && chatManager.acceptedConversations.isEmpty && searchText.isEmpty {
      ProgressView("Loading chats…")
    }
  }
  
  // MARK: - Helper Methods
  
  private func contactRowButton(for profileBasic: ChatBskyActorDefs.ProfileViewBasic) -> some View {
    Button {
      onSelectSearchResult?(profileBasic)
    } label: {
      HStack(spacing: DesignTokens.Spacing.base) {
        ChatProfileAvatarView(profile: profileBasic, size: DesignTokens.Size.avatarLG)
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
          Text(verbatim: profileBasic.displayName ?? "")
            .designCallout()
            .foregroundColor(.primary)
          Text(verbatim: "@\(profileBasic.handle.description)")
            .designFootnote()
            .foregroundColor(.secondary)
        }
      }
    }
    .buttonStyle(.plain)
    .spacingSM(.vertical)
  }
  
  private func conversationRowView(for convo: ChatBskyConvoDefs.ConvoView, showMuteOption: Bool) -> some View {
    ConversationRow(
      convo: convo,
      currentUserDID: AppStateManager.shared.authentication.state.userDID ?? ""
    )
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      swipeActionsContent(for: convo, showMuteOption: showMuteOption)
    }
    .modifier(ConversationContextMenu(conversation: convo))
//    .listRowBackground(
//      // Show selection state
//      selectedConvoId == convo.id
//        ? Color.accentColor.opacity(0.1)
//        : Color.clear
//    )
//    .listRowInsets(EdgeInsets()) // Remove default list row insets to allow our custom row to fill the space
  }
  
  @ViewBuilder
  private func swipeActionsContent(for convo: ChatBskyConvoDefs.ConvoView, showMuteOption: Bool) -> some View {
    Button(role: .destructive) {
      Task { await chatManager.leaveConversation(convoId: convo.id) }
    } label: {
      Label("Delete", systemImage: "trash")
    }
    
    if showMuteOption {
      Button {
        if convo.muted {
          Task { await chatManager.unmuteConversation(convoId: convo.id) }
        } else {
          Task { await chatManager.muteConversation(convoId: convo.id) }
        }
      } label: {
        if convo.muted {
          Label("Unmute", systemImage: "bell")
        } else {
          Label("Mute", systemImage: "bell.slash")
        }
      }
      .tint(convo.muted ? Color.accentColor : .orange)
    } else {
      Button {
        Task { await chatManager.muteConversation(convoId: convo.id) }
      } label: {
        Label("Mute", systemImage: "bell.slash")
      }
    }
  }
}


// ConversationListView requires ChatManager state; preview from ChatTabView instead

#endif
