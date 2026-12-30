#if os(macOS)
  import Petrel
  import SwiftUI

  // MARK: - In-Chat Search & Shared Gallery

  extension MacOSBlueskyConversationView {
    @ViewBuilder
    var searchToolbarItems: some View {
      Button {
        openInChatSearch()
      } label: {
        Label("Search in Chat", systemImage: "magnifyingglass")
      }
      .keyboardShortcut("f", modifiers: [.command, .shift])
      .help(Text("Search in Chat (⇧⌘F)", comment: "Tooltip for Search in Chat button on macOS."))

      Button {
        openSharedGallery()
      } label: {
        Label("Shared Media & Links", systemImage: "photo.on.rectangle.angled")
      }
      .help(Text("Shared Media & Links", comment: "Tooltip for Shared Media & Links button on macOS."))
    }

    var sharedGallerySheet: some View {
      ChatSharedGalleryView(
        conversationTitle: conversationTitle,
        items: sharedGalleryItems,
        canLoadOlderHistory: controller.dataSource?.hasMoreMessages ?? false,
        isLoadingOlderHistory: searchState.isLoadingOlderHistory,
        onLoadOlderHistory: { loadOlderHistoryForSearch() },
        onJumpToMessage: { item in
          showingSharedGallery = false
          Task { @MainActor in
            await jumpToMessage(id: item.messageID)
          }
        },
        onOpenPostURI: { uri in
          openSharedGalleryPostURI(uri)
        }
      )
      .applyAppStateEnvironment(appState)
      .frame(minWidth: 480, minHeight: 520)
    }

    func openInChatSearch() {
      searchState.canLoadOlderHistory = controller.dataSource?.hasMoreMessages ?? false
      searchState.present()
    }

    func dismissInChatSearch() {
      searchTask?.cancel()
      searchTask = nil
      searchState.dismiss()
    }

    func handleInChatSearchQueryChanged(_ query: String) {
      searchTask?.cancel()
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        searchState.updateMatches([])
        searchState.isSearching = false
        return
      }
      searchState.isSearching = true
      searchTask = Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, let dataSource = controller.dataSource else { return }
        let hits = dataSource.searchLoadedMessages(query: trimmed)
        searchState.canLoadOlderHistory = dataSource.hasMoreMessages
        searchState.isSearching = false
        searchState.updateMatches(hits)
        if let activeHit = searchState.currentMatch {
          scrollToMessageRequest = ChatScrollToMessageRequest(
            messageID: activeHit.messageID,
            highlightQuery: trimmed
          )
        }
      }
    }

    func stepSearchMatch(direction: Int) {
      let hit = direction < 0 ? searchState.stepPrevious() : searchState.stepNext()
      guard let hit else { return }
      scrollToMessageRequest = ChatScrollToMessageRequest(
        messageID: hit.messageID,
        highlightQuery: searchState.hasActiveQuery ? searchState.query : nil
      )
    }

    func loadOlderHistoryForSearch() {
      guard let dataSource = controller.dataSource, !searchState.isLoadingOlderHistory else { return }
      searchState.isLoadingOlderHistory = true
      let preservedID = searchState.currentMatch?.messageID
      Task { @MainActor in
        let didLoadMore = await dataSource.loadOlderMessagesPageForSearch()
        searchState.isLoadingOlderHistory = false
        searchState.canLoadOlderHistory = dataSource.hasMoreMessages
        if didLoadMore, searchState.hasActiveQuery {
          let hits = dataSource.searchLoadedMessages(query: searchState.query)
          searchState.updateMatches(hits, preservingMessageID: preservedID)
          if preservedID == nil, let activeHit = searchState.currentMatch {
            scrollToMessageRequest = ChatScrollToMessageRequest(
              messageID: activeHit.messageID,
              highlightQuery: searchState.query
            )
          }
        }
      }
    }

    func openSharedGallery() {
      showingSharedGallery = true
    }

    var sharedGalleryItems: [ChatSharedGalleryItem] {
      controller.dataSource?.sharedGalleryItems() ?? []
    }

    func jumpToMessage(
      id messageID: String,
      highlightQuery: String? = nil,
      scope: ChatMessageJumpScope? = nil
    ) async {
      let expectedSceneID = scope?.sceneID ?? sceneContext.sceneID
      let expectedAccountDID = scope?.accountDID ?? appState.userDID
      let expectedConvoID = scope?.conversationID ?? convoId
      guard
        !sceneContext.isInvalidated,
        sceneContext.sceneID == expectedSceneID,
        appState.userDID == expectedAccountDID,
        convoId == expectedConvoID,
        let dataSource = controller.dataSource
      else {
        return
      }
      if !dataSource.messages.contains(where: { $0.id == messageID }), dataSource.hasMoreMessages {
        for _ in 0..<6 {
          let loaded = await dataSource.loadOlderMessagesPageForSearch()
          guard
            !sceneContext.isInvalidated,
            sceneContext.sceneID == expectedSceneID,
            appState.userDID == expectedAccountDID,
            convoId == expectedConvoID
          else {
            return
          }
          if dataSource.messages.contains(where: { $0.id == messageID }) || !loaded {
            break
          }
        }
      }
      guard
        !sceneContext.isInvalidated,
        sceneContext.sceneID == expectedSceneID,
        appState.userDID == expectedAccountDID,
        convoId == expectedConvoID
      else {
        return
      }
      scrollToMessageRequest = ChatScrollToMessageRequest(
        messageID: messageID,
        highlightQuery: highlightQuery
      )
    }

    func openSharedGalleryPostURI(_ uri: String) {
      guard let postURI = try? ATProtocolURI(uriString: uri) else { return }
      showingSharedGallery = false
      sceneContext.navigationManager.navigate(
        to: .post(postURI),
        in: AppNavigationManager.chatTabIndex
      )
    }

    func consumePendingMessageJumpIfNeeded() {
      guard !sceneContext.isInvalidated else { return }
      let scope = ChatMessageJumpScope(
        sceneID: sceneContext.sceneID,
        accountDID: appState.userDID,
        transport: .bluesky,
        conversationID: convoId
      )
      guard let target = ChatMessageJumpTargetStore.shared.consumePendingJump(for: scope) else {
        return
      }
      Task { @MainActor in
        await jumpToMessage(
          id: target.messageID,
          highlightQuery: target.highlightQuery,
          scope: scope
        )
      }
    }
  }
#endif
