#if os(iOS)
  import CatbirdMLSCore
  import Petrel
  import SwiftUI

  // MARK: - Extracted Conversation List (Hosted by UIKit ChatListHostViewController)

  struct ChatConversationListView: View {
    @Environment(AppState.self) var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.catbirdTheme) var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .modifier(
          DeviceApprovalTracking(
            model: self.deviceApproval,
            isActive: self.session.isTabVisible,
            handlesDevicesRoute: true
          )
        )
        .themedPrimaryBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
        .background(MLSIntroSheetHost(isActive: self.session.isTabVisible))
        .onChange(of: self.session.blueskyLoadSnapshot(for: self.appState)) { _, newValue in
          guard self.session.isTabVisible else { return }
          self.coordinator.syncBlueskyLoadState(newValue)
        }
        .onReceive(NotificationCenter.default.publisher(for: ChatInboxTriageStore.didChangeNotification)) { note in
          self.session.handleTriageNotification(note, userDID: self.appState.userDID)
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
        .modifier(
          ChatInboxPromptAlertModifier(
            session: self.session,
            inboxPrompt: self.$inboxPrompt
          )
        )
        .alert("Messages", isPresented: self.$session.isShowingErrorAlert) {
          self.errorAlertActions
        } message: {
          if let lastErrorMessage = self.session.lastErrorMessage {
            Text(lastErrorMessage)
          } else {
            Text("Something went wrong. Try again.")
          }
        }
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
          onSelectMessage: { result in
            self.onSelectConversation(result.conversationID)
          },
          contactRow: { profileBasic, isDisabled in
            self.contactRow(for: profileBasic, isDisabled: isDisabled)
          },
          conversationRow: { item in
            self.unifiedRow(for: item)
          }
        )
      } else {
        if !self.coordinator.conversations.isEmpty || self.session.effectiveFilter != .all {
          Section {
            ChatInboxFilterStrip(
              filters: self.session.availableFilters,
              selectedFilter: self.$session.activeFilter
            )
            .listRowInsets(EdgeInsets(top: Space.xs, leading: 0, bottom: Space.sm, trailing: 0))
            .listRowSeparator(.hidden)
            .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
          }
          .listSectionSeparator(.hidden)
        }

        ChatInboxNoticeBanners(
          session: self.session,
          deviceApproval: self.deviceApproval,
          onRetryPartialFailure: {
            Task { await self.session.refreshAllConversations(appState: self.appState) }
          }
        )

        let partitions = self.session.filteredPartitions()

        if !partitions.pinned.isEmpty {
          Section {
            ChatInboxPinnedSectionHeader()
              .listRowInsets(EdgeInsets(top: Space.xs, leading: Space.lg, bottom: Space.xs, trailing: Space.lg))
              .listRowSeparator(.hidden)
              .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)

            ForEach(partitions.pinned) { item in
              self.unifiedRow(for: item)
                .listRowSeparator(
                  item.id == partitions.pinned.first?.id ? .hidden : .visible,
                  edges: .top
                )
                .listRowSeparator(
                  item.id == partitions.pinned.last?.id ? .hidden : .visible,
                  edges: .bottom
                )
            }

            CatbirdHairline(extent: .fullWidth)
              .listRowInsets(EdgeInsets(top: Space.xs, leading: 0, bottom: Space.xs, trailing: 0))
              .listRowSeparator(.hidden)
              .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
          }
          .listSectionSeparator(.hidden)
        }

        Section {
          if self.session.effectiveFilter == .all {
            MessageRequestsInboxRow()
              .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
          }

          ForEach(partitions.unpinned) { item in
            self.unifiedRow(for: item)
              .listRowSeparator(
                item.id == partitions.unpinned.first?.id ? .hidden : .visible,
                edges: .top
              )
          }

          if self.isFilteredEmpty {
            self.filteredEmptyState
              .modifier(ChatInboxStateRowStyle())
          } else if self.statePlacement == .row {
            self.inboxState.modifier(ChatInboxStateRowStyle())
          }

          if self.session.shouldShowPagination(for: self.appState.chatManager) {
            self.paginationView
          } else if self.session.shouldShowPaginationFailure(for: self.appState.chatManager) {
            self.paginationFailureView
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
  }

  extension ChatConversationListView {
    @ViewBuilder
    private var listOverlay: some View {
      let chatManager = self.appState.chatManager
      if !self.session.searchText.isEmpty {
        if chatManager.filteredProfiles.isEmpty
          && self.session.filteredUnifiedConversations(currentUserDID: self.appState.userDID).isEmpty
          && self.session.messageSearchResults.isEmpty
          && !self.session.isSearchingMessages
        {
          ContentUnavailableView.search(text: self.session.searchText)
        }
      } else if self.statePlacement == .overlay {
        self.inboxState
      }
    }

    private var isFilteredEmpty: Bool {
      self.session.shouldShowFilteredEmpty(for: self.appState.chatManager)
    }

    @ViewBuilder
    private var filteredEmptyState: some View {
      let filter = self.session.effectiveFilter
      CatbirdEmptyState(
        filter.emptyStateTitle,
        message: filter.emptyStateMessage
      ) {
        Button("Show All Chats") {
          Motion.withAnimation(MotionIntent.instant, reduceMotion: self.reduceMotion) {
            self.session.activeFilter = .all
          }
        }
        .buttonStyle(.catbird(.tonal, size: .md))
        .accessibilityIdentifier("chat.inbox.showAllChats")
      }
    }

    private var statePlacement: ChatInboxStatePlacement {
      let notices = ChatInboxNotice.visible(
        appState: self.appState, session: self.session, deviceApproval: self.deviceApproval)
      return .of(self.coordinator.inboxLoadStatus, hasNotices: !notices.isEmpty)
    }

    @ViewBuilder
    private var inboxState: some View {
      switch self.coordinator.inboxLoadStatus {
      case .loading:
        ProgressView()
      case .fullFailure(let message):
        self.fullFailureView(message: message)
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

    @ViewBuilder
    private var paginationView: some View {
      ProgressView("Loading more…")
        .frame(maxWidth: .infinity)
        .padding(Space.lg)
        .listRowSeparator(.hidden)
        .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
        .task(id: self.session.effectiveFilter) {
          await self.session.loadNextBlueskyPage(for: self.appState.chatManager)
        }
    }

    @ViewBuilder
    private var paginationFailureView: some View {
      ChatInboxPaginationFailureRow {
        Task {
          await self.session.retryBlueskyPagination(for: self.appState.chatManager)
        }
      }
      .listRowSeparator(.hidden)
      .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
    }

    @ViewBuilder
    private func fullFailureView(message: String) -> some View {
      let title = String(
        localized: "Couldn’t Load Messages",
        comment: "Error state title when messages fail to load."
      )
      if self.appState.chatManager.errorState == .customServerUnauthorized {
        ErrorStateView(
          error: ChatManager.ChatError.customServerUnauthorized,
          title: title,
          serverTarget: .chat,
          style: .overlay,
          retryAction: { Task { await self.session.refreshAllConversations(appState: self.appState) } }
        )
      } else {
        ErrorStateView(
          message: message,
          title: title,
          systemImage: "wifi.exclamationmark",
          style: .overlay,
          retryAction: { Task { await self.session.refreshAllConversations(appState: self.appState) } }
        )
      }
    }

    @ViewBuilder
    private var errorAlertActions: some View {
      if self.session.isCustomServerUnauthorizedError {
        Button("Reset to Bluesky") {
          self.session.dismissErrorAlert(appState: self.appState)
          Task { @MainActor in
            if await self.appState.resetServersToBlueskyDefaults() {
              await self.session.refreshAllConversations(appState: self.appState)
            }
          }
        }
        Button("Open Servers Settings") {
          self.session.dismissErrorAlert(appState: self.appState)
          self.sceneContext.presentSettings(.servers)
        }
      }
      Button("OK", role: .cancel) {
        self.session.dismissErrorAlert(appState: self.appState)
      }
    }
  }
#endif
