#if os(macOS)
import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI

// MARK: - macOS Chat Sidebar

/// Unified conversation list pane for macOS. Shows both Bluesky DM and MLS
/// conversations sorted by last activity, with inline search, message requests,
/// and right-click context menus.
@available(macOS 13.0, *)
struct MacOSChatSidebar: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Bindable var coordinator: UnifiedChatCoordinator
  @Binding var selectedConvoId: String?
  @Binding var searchText: String

  var onNewConversation: () -> Void = {}
  var onRefresh: () -> Void = {}
  @State private var deviceApproval = DeviceApprovalModel()

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSChatSidebar")

  var body: some View {
    VStack(spacing: 0) {
      sidebarHeader
      CatbirdHairline(extent: .fullWidth)

      List(selection: $selectedConvoId) {
        if !searchText.isEmpty {
          searchResultsContent
        } else {
          if appState.isMLSRuntimeAllowed, deviceApproval.copy != nil {
            Section {
              DeviceApprovalCard(model: deviceApproval)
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
        if coordinator.conversations.isEmpty && !appState.chatManager.loadingConversations && searchText.isEmpty {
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
        }
      }
    }
    .background(theme.surface(.canvas))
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

    if !appState.chatManager.filteredConversations.isEmpty {
      Section("Conversations") {
        ForEach(appState.chatManager.filteredConversations) { convo in
          MacOSUnifiedConversationRow(
            item: .bluesky(convo),
            currentUserDID: appState.userDID
          )
          .tag(convo.id)
          .listRowBackground(selectedConvoId == convo.id ? theme.surface(.elevated) : Color.clear)
          .contextMenu {
            conversationContextMenu(for: .bluesky(convo))
          }
        }
      }
    }

    if appState.chatManager.filteredProfiles.isEmpty && appState.chatManager.filteredConversations.isEmpty {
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
      Button("Leave Conversation", role: .destructive) {
        Task { await appState.chatManager.leaveConversation(convoId: convo.id) }
      }

    case .mls(let convo, _, _, _, _, _):
      if convo.isMuted {
        Button("Unmute") {
          toggleMLSMute(convo)
        }
      } else {
        Button("Mute") {
          toggleMLSMute(convo)
        }
      }
      Divider()
      Button("Leave Group", role: .destructive) {
        leaveMLSConversation(convo)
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
    Task {
      if let convoId = await appState.chatManager.startConversationWith(userDID: profile.did.didString()) {
        await MainActor.run { selectedConvoId = convoId }
      }
    }
  }

  private func leaveMLSConversation(_ conversation: MLSConversationModel) {
    let convoID = conversation.conversationID
    Task {
      guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else { return }
      do {
        _ = try await mlsCoordinator.leaveConversation(conversationId: convoID)
        await MLSImageCache.shared.purge(for: mlsCoordinator.accountDid)
        await MainActor.run {
          var updatedState = coordinator.mlsState
          updatedState.conversations.removeAll { $0.conversationID == convoID }
          updatedState.participants.removeValue(forKey: convoID)
          updatedState.unreadCounts.removeValue(forKey: convoID)
          updatedState.lastMessages.removeValue(forKey: convoID)
          updatedState.memberChanges.removeValue(forKey: convoID)
          coordinator.mlsState = updatedState
          if selectedConvoId == convoID { selectedConvoId = nil }
          NotificationCenter.default.post(name: Notification.Name("MLSConversationLeft"), object: convoID)
        }
        appState.updateMLSUnreadCount()
      } catch {
        // Keep conversation visible locally if server/SDK leave fails.
      }
    }
  }

  private func toggleMLSMute(_ conversation: MLSConversationModel) {
    let convoID = conversation.conversationID
    let defaults = UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
    let muteKey = "mls.mutedUntil.\(appState.userDID.lowercased()).\(convoID)"
    if conversation.isMuted {
      defaults.removeObject(forKey: muteKey)
    } else {
      defaults.set(Date.distantFuture.timeIntervalSince1970, forKey: muteKey)
    }
    appState.stateInvalidationBus.notify(.mlsConversationListChanged)
  }
}
#endif
