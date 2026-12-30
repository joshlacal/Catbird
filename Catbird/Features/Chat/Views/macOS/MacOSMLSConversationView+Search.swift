#if os(macOS)
  import CatbirdMLSCore
  import Petrel
  import SwiftUI

  // MARK: - In-Chat Search & Shared Gallery

  extension MacOSMLSOrdinaryConversationView {
    var sharedGallerySheet: some View {
      ChatSharedGalleryView(
        conversationTitle: displayTitle,
        items: sharedGalleryItems,
        isLoading: isLoadingSharedGallery,
        onJumpToMessage: { item in
          showingSharedGallery = false
          Task { @MainActor in
            await jumpToMessage(id: item.messageID, seq: item.seq)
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
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, let dataSource = controller.dataSource else { return }
        let hits = await dataSource.searchMessages(
          query: trimmed,
          coordinator: appState.mlsCoordinator
        )
        guard !Task.isCancelled else { return }
        searchState.isSearching = false
        searchState.updateMatches(hits)
        if let activeHit = searchState.currentMatch {
          await jumpToMessage(id: activeHit.messageID, seq: activeHit.seq)
        }
      }
    }

    func stepSearchMatch(direction: Int) {
      let hit = direction < 0 ? searchState.stepPrevious() : searchState.stepNext()
      guard let hit else { return }
      Task { @MainActor in
        await jumpToMessage(id: hit.messageID, seq: hit.seq)
      }
    }

    func openSharedGallery() {
      showingSharedGallery = true
      isLoadingSharedGallery = true
      Task { @MainActor in
        if let dataSource = controller.dataSource {
          sharedGalleryItems = await dataSource.loadSharedGalleryItems(
            coordinator: appState.mlsCoordinator
          )
        } else {
          sharedGalleryItems = []
        }
        isLoadingSharedGallery = false
      }
    }

    func jumpToMessage(id messageID: String, seq: Int64? = nil) async {
      guard let dataSource = controller.dataSource else { return }
      _ = await dataSource.ensureMessageLoaded(id: messageID, seq: seq)
      scrollToMessageRequest = ChatScrollToMessageRequest(
        messageID: messageID,
        highlightQuery: searchState.hasActiveQuery ? searchState.query : nil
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
      guard
        let target = ChatMessageJumpTargetStore.shared.consumePendingJump(
          for: conversationId
        )
      else {
        return
      }
      Task { @MainActor in
        await jumpToMessage(id: target.messageID, seq: target.seq)
      }
    }
  }
#endif
