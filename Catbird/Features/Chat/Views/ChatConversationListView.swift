#if os(iOS)
  import CatbirdMLSCore
  import Petrel
  import SwiftUI

  // MARK: - Extracted Conversation List (Hosted by UIKit ChatListHostViewController)

  struct ChatConversationListView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme

    @Bindable var session: ChatTabSessionController
    @Bindable var deviceApproval: DeviceApprovalModel
    @Binding var inboxPrompt: ChatInboxPrompt?
    let isSplitActive: Bool
    let onSelectConversation: (String) -> Void
    let onNewMessage: () -> Void

    private var coordinator: UnifiedChatCoordinator {
      self.session.coordinator
    }

    var body: some View {
      self.conversationList
        // Keyed on the account, not per row: explicit `.id()` on rows inside a List's
        // ForEach breaks the collection view diff (UICollectionView "invalid number of
        // items in section" crash when an update lands mid-transition).
        .id(self.appState.userDID)
        .listStyle(.plain)
        // A conversation that moves (new message, send) slides to its new place.
        .catbirdAnimation(Motion.enter, value: self.coordinator.conversations.map(\.id))
        .scrollContentBackground(.hidden)
        .modifier(DeviceApprovalTracking(model: self.deviceApproval, isActive: self.session.isTabVisible))
        .themedPrimaryBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
        .background(MLSIntroSheetHost(isActive: self.session.isTabVisible))
        .onChange(of: self.session.blueskyLoadSnapshot(for: self.appState)) { _, newValue in
          guard self.session.isTabVisible else { return }
          self.coordinator.syncBlueskyLoadState(newValue)
        }
        .refreshable {
          await self.session.refreshAllConversations(appState: self.appState)
        }
        .overlay {
          self.listOverlay
        }
        // One alert layer, not stacked per action: this body sits inside the eagerly-built
        // tab tree, where each extra modifier layer grows the composed view value on the
        // main thread stack.
        .alert(
          self.inboxPrompt?.title ?? "",
          isPresented: Binding(
            get: { self.inboxPrompt != nil },
            set: { if !$0 { self.inboxPrompt = nil } }
          ),
          presenting: self.inboxPrompt
        ) { prompt in
          switch prompt.kind {
          case .confirmLeaveBluesky(let convo, let isOwnedGroup):
            Button(prompt.cancelButtonTitle, role: .cancel) { self.inboxPrompt = nil }
            Button(prompt.confirmButtonTitle, role: .destructive) {
              self.inboxPrompt = nil
              self.leaveBlueskyConversation(convo, isOwnedGroup: isOwnedGroup)
            }
          case .confirmDeleteMLSForMe(let convo, let targetDID):
            Button(prompt.cancelButtonTitle, role: .cancel) { self.inboxPrompt = nil }
            Button(prompt.confirmButtonTitle, role: .destructive) {
              self.inboxPrompt = nil
              self.deleteMLSConversationForMe(convo, targetDID: targetDID)
            }
          case .confirmLeaveMLS(let convo):
            Button(prompt.cancelButtonTitle, role: .cancel) { self.inboxPrompt = nil }
            Button(prompt.confirmButtonTitle, role: .destructive) {
              self.inboxPrompt = nil
              self.leaveMLSConversation(convo)
            }
          case .status:
            Button(prompt.cancelButtonTitle, role: .cancel) { self.inboxPrompt = nil }
          }
        } message: { prompt in
          Text(verbatim: prompt.message)
        }
        .alert(isPresented: self.$session.isShowingErrorAlert, content: self.createErrorAlert)
    }

    @ViewBuilder
    private var conversationList: some View {
      if self.isSplitActive {
        List(
          selection: Binding(
            get: { self.session.selectedConvoId },
            set: { newValue in
              if let newValue, newValue != self.session.selectedConvoId {
                self.onSelectConversation(newValue)
              }
            }
          )
        ) {
          self.conversationListRows
        }
      } else {
        List {
          self.conversationListRows
        }
      }
    }

    @ViewBuilder
    private var conversationListRows: some View {
      if !self.session.searchText.isEmpty {
        ChatInboxSearchSections(
          session: self.session,
          usesSettingsSectionStyle: true,
          contactRow: { profileBasic, isDisabled in
            self.contactRow(for: profileBasic, isDisabled: isDisabled)
          },
          conversationRow: { item in
            self.unifiedRow(for: item)
          }
        )
      } else {
        ChatInboxNoticeBanners(
          session: self.session,
          deviceApproval: self.deviceApproval,
          onRetryPartialFailure: {
            Task { await self.session.refreshAllConversations(appState: self.appState) }
          }
        )

        Section {
          MessageRequestsInboxRow()
            .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)

          ForEach(self.coordinator.conversations) { item in
            self.unifiedRow(for: item)
              .listRowSeparator(
                item.id == self.coordinator.conversations.first?.id ? .hidden : .visible,
                edges: .top
              )
          }

          if self.session.shouldShowPagination(for: self.appState.chatManager) {
            self.paginationView
          }

          Spacer()
            .frame(height: Space.x5l + Space.x3l)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        .listSectionSeparator(.hidden, edges: .top)
      }
    }

    @ViewBuilder
    private var listOverlay: some View {
      let chatManager = self.appState.chatManager
      if !self.session.searchText.isEmpty {
        if chatManager.filteredProfiles.isEmpty
          && self.session.filteredUnifiedConversations(currentUserDID: self.appState.userDID).isEmpty
        {
          ContentUnavailableView.search(text: self.session.searchText)
        }
      } else {
        switch self.coordinator.inboxLoadStatus {
        case .loading:
          ProgressView()
        case .fullFailure(let message):
          ErrorStateView(
            message: message,
            title: String(
              localized: "Couldn’t Load Messages",
              comment: "Error state title when messages fail to load."
            ),
            systemImage: "wifi.exclamationmark",
            style: .overlay,
            retryAction: { Task { await self.session.refreshAllConversations(appState: self.appState) } }
          )
        case .empty:
          CatbirdEmptyState(
            "It’s Quiet in Here",
            message: "Start a chat and it will show up here."
          ) {
            Button("New Message") {
              self.onNewMessage()
            }
            .buttonStyle(.catbird(.primary, size: .md))
          }
        case .partialFailure, .ready:
          EmptyView()
        }
      }
    }

    @ViewBuilder
    private func selectableConversationRow<Content: View>(
      id: String,
      @ViewBuilder content: () -> Content
    ) -> some View {
      if self.isSplitActive {
        content()
          .tag(id)
      } else {
        Button {
          self.onSelectConversation(id)
        } label: {
          content()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }

    @ViewBuilder
    private func unifiedRow(for item: UnifiedConversation) -> some View {
      switch item {
      case .bluesky(let convo):
        self.selectableConversationRow(id: item.id) {
          ConversationRow(convo: convo, currentUserDID: self.appState.userDID)
        }
        .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
        .modifier(
          BlueskySwipeActions(
            conversation: convo,
            onRequestLeave: { conversation, isOwnedGroup in
              self.inboxPrompt = .leaveBluesky(conversation, isOwnedGroup: isOwnedGroup)
            }
          )
        )
        .modifier(
          ConversationContextMenu(
            conversation: convo,
            onRequestLeave: { conversation, isOwnedGroup in
              self.inboxPrompt = .leaveBluesky(conversation, isOwnedGroup: isOwnedGroup)
            }
          )
        )

      case .mls(let convo, let participants, let unreadCount, let lastMessage, let memberChange, _):
        self.selectableConversationRow(id: item.id) {
          MLSConversationRowView(
            conversation: convo,
            participants: participants,
            recentMemberChange: memberChange,
            unreadCount: unreadCount,
            lastMessage: lastMessage
          )
        }
        .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          Button(role: .destructive) {
            self.inboxPrompt = .deleteMLSForMe(convo, targetDID: self.appState.userDID)
          } label: {
            Label("Delete for Me", systemImage: "trash")
          }
          Button(role: .destructive) {
            self.inboxPrompt = .leaveMLS(convo)
          } label: {
            Label("Leave", systemImage: "rectangle.portrait.and.arrow.right")
          }
          Button {
            self.toggleMLSMute(convo)
          } label: {
            if convo.isMuted {
              Label("Unmute", systemImage: "bell")
            } else {
              Label("Mute", systemImage: "bell.slash")
            }
          }
          .tint(convo.isMuted ? self.theme.accentChrome : self.theme.semantic(.warning))
        }
        .contextMenu {
          Button {
            self.markMLSConversationAsRead(convo)
          } label: {
            Label("Mark as Read", systemImage: "envelope.open")
          }
          .disabled(unreadCount == 0)

          Button {
            self.toggleMLSMute(convo)
          } label: {
            if convo.isMuted {
              Label("Unmute", systemImage: "bell")
            } else {
              Label("Mute", systemImage: "bell.slash")
            }
          }

          Divider()

          Button {
            self.openMLSConversationInfo(convo.conversationID)
          } label: {
            Label("Chat Info", systemImage: "info.circle")
          }

          Divider()

          Button(role: .destructive) {
            self.inboxPrompt = .deleteMLSForMe(convo, targetDID: self.appState.userDID)
          } label: {
            Label("Delete for Me", systemImage: "trash")
          }

          Button(role: .destructive) {
            self.inboxPrompt = .leaveMLS(convo)
          } label: {
            Label("Leave Conversation", systemImage: "rectangle.portrait.and.arrow.right")
          }
        }
      }
    }

    @ViewBuilder
    private func contactRow(
      for profileBasic: ChatBskyActorDefs.ProfileViewBasic,
      isDisabled: Bool
    ) -> some View {
      Button {
        self.startConversation(with: profileBasic)
      } label: {
        HStack {
          ChatProfileAvatarView(profile: profileBasic, size: AvatarSize.md)
          VStack(alignment: .leading) {
            Text(profileBasic.chatDisplayName)
              .appFont(AppTextRole.headline)
              .foregroundStyle(self.theme.text(.primary))
            Text(verbatim: "@\(profileBasic.handle.description)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(self.theme.text(.secondary))
            if isDisabled {
              Text("Can’t be messaged")
                .appFont(AppTextRole.caption)
                .foregroundStyle(self.theme.text(.secondary))
            }
          }
        }
        .padding(.vertical, Space.sm)
      }
      .buttonStyle(.plain)
      .disabled(isDisabled)
      .opacity(isDisabled ? 0.5 : 1)
      .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
    }

    @ViewBuilder
    private var paginationView: some View {
      ProgressView("Loading more…")
        .frame(maxWidth: .infinity)
        .padding(Space.lg)
        .listRowSeparator(.hidden)
        .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
        .onAppear {
          Task {
            await self.appState.chatManager.loadConversations(refresh: false)
          }
        }
    }

    private func createErrorAlert() -> Alert {
      let messageView: Text =
        if let lastErrorMessage = self.session.lastErrorMessage {
          Text(lastErrorMessage)
        } else {
          Text("Something went wrong. Try again.")
        }
      return Alert(
        title: Text("Messages"),
        message: messageView,
        dismissButton: .default(Text("OK")) {
          self.session.dismissErrorAlert(appState: self.appState)
        }
      )
    }

    private func startConversation(with profile: ChatBskyActorDefs.ProfileViewBasic) {
      let viewerDID = self.appState.userDID
      Task { @MainActor in
        let outcome = await self.session.resolveContactRoute(for: profile, appState: self.appState)
        switch outcome {
        case .openConversation(let convoID):
          self.onSelectConversation(convoID)
        case .startNewConversation(let newRecipient):
          MLSDirectDraftRoute.rememberRecipient(newRecipient, accountDID: viewerDID)
          self.onSelectConversation(MLSDirectDraftRoute.selectionID(recipientDID: newRecipient.did))
        case .blockedDisabled, .ignoredAccountSwitch:
          break
        }
      }
    }

    private func openMLSConversationInfo(_ convoID: String) {
      self.onSelectConversation(convoID)
      NotificationCenter.default.post(
        name: Notification.Name("MLSOpenConversationInfo"),
        object: convoID
      )
    }

    private func leaveBlueskyConversation(
      _ conversation: ChatBskyConvoDefs.ConvoView,
      isOwnedGroup: Bool
    ) {
      Task {
        await self.session.leaveBlueskyConversation(
          conversation,
          isOwnedGroup: isOwnedGroup,
          appState: self.appState
        )
      }
    }

    private func markMLSConversationAsRead(_ conversation: MLSConversationModel) {
      Task {
        if let errorMessage = await self.session.markMLSConversationAsRead(
          conversation,
          appState: self.appState
        ) {
          self.inboxPrompt = .status(
            title: String(
              localized: "Couldn’t Mark as Read",
              comment: "Alert title when marking an encrypted conversation as read fails"
            ),
            message: errorMessage
          )
        }
      }
    }

    private func deleteMLSConversationForMe(_ conversation: MLSConversationModel, targetDID: String) {
      self.session.deleteMLSConversationForMe(
        conversation,
        targetDID: targetDID,
        appState: self.appState
      )
    }

    private func leaveMLSConversation(_ conversation: MLSConversationModel) {
      Task {
        let outcome = await self.session.leaveMLSConversation(conversation, appState: self.appState)
        if case .failed(let errorMessage) = outcome {
          self.inboxPrompt = .status(
            title: String(
              localized: "Couldn’t Leave Conversation",
              comment: "Alert title when leaving an encrypted conversation fails"
            ),
            message: errorMessage
          )
        }
      }
    }

    private func toggleMLSMute(_ conversation: MLSConversationModel) {
      self.session.toggleMLSMute(conversation, appState: self.appState)
    }
  }

  // MARK: - Supporting Modifiers

  private struct BlueskySwipeActions: ViewModifier {
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme

    let conversation: ChatBskyConvoDefs.ConvoView
    let onRequestLeave: (ChatBskyConvoDefs.ConvoView, Bool) -> Void

    func body(content: Content) -> some View {
      content
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          Button(role: .destructive) {
            let isOwnedGroup = self.conversation.isOwnedGroupConversation(
              currentUserDID: self.appState.userDID
            )
            self.onRequestLeave(self.conversation, isOwnedGroup)
          } label: {
            Label("Leave", systemImage: "rectangle.portrait.and.arrow.right")
          }

          Button {
            if self.conversation.muted {
              Task { await self.appState.chatManager.unmuteConversation(convoId: self.conversation.id) }
            } else {
              Task { await self.appState.chatManager.muteConversation(convoId: self.conversation.id) }
            }
          } label: {
            if self.conversation.muted {
              Label("Unmute", systemImage: "bell")
            } else {
              Label("Mute", systemImage: "bell.slash")
            }
          }
          .tint(self.conversation.muted ? self.theme.accentChrome : self.theme.semantic(.warning))
        }
    }
  }
#endif
