#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - In-Chat Search & Shared Media Gallery

  extension BlueskyConversationViewController {
    func presentInChatSearch(initialQuery: String = "") {
      self.searchState.canLoadOlderHistory = self.controller.dataSource?.hasMoreMessages ?? false
      self.searchState.present(initialQuery: initialQuery)
      self.mountSearchChromeIfNeeded()
      self.collectionViewController?.composerView?.isHidden = true
      if !initialQuery.isEmpty {
        self.runBlueskyLoadedSearch(query: initialQuery)
      }
    }

    func dismissInChatSearch() {
      self.searchTask?.cancel()
      self.searchTask = nil
      self.searchState.dismiss()
      self.unmountSearchChrome()
      self.collectionViewController?.composerView?.isHidden = false
    }

    func presentSharedMediaGallery() {
      guard let dataSource = self.controller.dataSource else { return }
      let title = self.conversationTitle
      let galleryHost = BlueskySharedGalleryHostSheet(
        conversationTitle: title,
        dataSource: dataSource,
        onJumpToMessage: { [weak self] item in
          self?.collectionViewController?.scrollToMessageWithSearchHighlight(id: item.messageID)
        },
        onOpenPostURI: { [weak self] uri in
          guard let atURI = try? ATProtocolURI(uriString: uri) else { return }
          self?.sceneContext.navigationManager.navigate(
            to: .post(atURI),
            in: AppNavigationManager.chatTabIndex
          )
        }
      )
      self.presentHostedSheet(galleryHost)
    }

    func consumePendingMessageJumpIfNeeded() {
      guard self.collectionViewController != nil else { return }
      guard
        let jump = self.controller.consumePendingMessageJumpIfNeeded(
          sceneContext: self.sceneContext,
          currentUserDID: self.appState.userDID
        )
      else {
        return
      }
      self.jumpToMessage(id: jump.messageID, scope: jump.scope)
    }

    func jumpToMessage(
      id messageID: String,
      scope: ChatMessageJumpScope? = nil
    ) {
      let expectedSceneID = scope?.sceneID ?? self.sceneContext.sceneID
      let expectedAccountDID = scope?.accountDID ?? self.appState.userDID
      let expectedConvoID = scope?.conversationID ?? self.convoId
      Task { @MainActor [weak self] in
        guard
          let self,
          !self.sceneContext.isInvalidated,
          self.sceneContext.sceneID == expectedSceneID,
          self.appState.userDID == expectedAccountDID,
          self.convoId == expectedConvoID,
          let dataSource = self.controller.dataSource
        else {
          return
        }
        let isStillValid = { [weak self] () -> Bool in
          guard let self else { return false }
          return !self.sceneContext.isInvalidated
            && self.sceneContext.sceneID == expectedSceneID
            && self.appState.userDID == expectedAccountDID
            && self.convoId == expectedConvoID
        }
        _ = await dataSource.ensureMessageLoadedForJump(
          id: messageID,
          maxPages: 6,
          shouldContinue: isStillValid
        )
        guard isStillValid() else {
          return
        }
        self.collectionViewController?.scrollToMessageWithSearchHighlight(id: messageID)
      }
    }

    private func runBlueskyLoadedSearch(query: String, preservingMessageID: String? = nil) {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        self.searchState.clearQuery()
        return
      }
      guard let dataSource = self.controller.dataSource else { return }
      self.searchState.canLoadOlderHistory = dataSource.hasMoreMessages
      let matches = dataSource.searchLoadedMessages(query: trimmed)
      self.searchState.updateMatches(matches, preservingMessageID: preservingMessageID)
      if preservingMessageID == nil, let first = self.searchState.currentMatch {
        self.collectionViewController?.scrollToMessageWithSearchHighlight(id: first.messageID)
      }
    }

    private func loadOlderMessagesForSearch() {
      guard let dataSource = self.controller.dataSource,
        !self.searchState.isLoadingOlderHistory
      else {
        return
      }
      self.searchState.isLoadingOlderHistory = true
      let preservedID = self.searchState.currentMatch?.messageID
      let activeQuery = self.searchState.query
      let expectedAccountDID = self.appState.userDID
      let expectedSceneID = self.sceneContext.sceneID
      self.searchTask?.cancel()
      self.searchTask = Task { @MainActor [weak self] in
        await dataSource.loadOlderMessagesPageForSearch()
        guard
          let self,
          !Task.isCancelled,
          !self.sceneContext.isInvalidated,
          self.sceneContext.sceneID == expectedSceneID,
          self.appState.userDID == expectedAccountDID
        else {
          return
        }
        self.searchState.isLoadingOlderHistory = false
        self.searchState.canLoadOlderHistory = dataSource.hasMoreMessages
        self.runBlueskyLoadedSearch(query: activeQuery, preservingMessageID: preservedID)
      }
    }

    private func mountSearchChromeIfNeeded() {
      self.mountSearchBarIfNeeded()
      self.mountSearchBottomBarIfNeeded()
    }

    private func mountSearchBarIfNeeded() {
      guard self.searchBarHostController == nil else { return }
      let bar = ChatInlineSearchBar(
        state: self.searchState,
        onQueryChanged: { [weak self] query in
          self?.runBlueskyLoadedSearch(query: query)
        },
        onStepPrevious: { [weak self] in
          if let match = self?.searchState.stepPrevious() {
            self?.collectionViewController?.scrollToMessageWithSearchHighlight(id: match.messageID)
          }
        },
        onStepNext: { [weak self] in
          if let match = self?.searchState.stepNext() {
            self?.collectionViewController?.scrollToMessageWithSearchHighlight(id: match.messageID)
          }
        },
        onLoadOlderHistory: { [weak self] in
          self?.loadOlderMessagesForSearch()
        },
        onDone: { [weak self] in
          self?.dismissInChatSearch()
        }
      )
      let host = self.makeSearchHostController(content: bar)
      NSLayoutConstraint.activate([
        host.view.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
        host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        host.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor)
      ])
      host.didMove(toParent: self)
      self.searchBarHostController = host
    }

    private func mountSearchBottomBarIfNeeded() {
      guard self.searchBottomBarHostController == nil else { return }
      let bottomBar = ChatSearchBottomBar(
        onJumpToLatest: { [weak self] in
          self?.collectionViewController?.scrollToLatestMessageFromSearch()
        },
        onOpenSharedGallery: { [weak self] in
          self?.presentSharedMediaGallery()
        }
      )
      let host = self.makeSearchHostController(content: bottomBar)
      NSLayoutConstraint.activate([
        host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        host.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        host.view.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor)
      ])
      host.didMove(toParent: self)
      self.searchBottomBarHostController = host
    }

    private func makeSearchHostController<Content: View>(
      content: Content
    ) -> UIHostingController<CatbirdLeafRootView<Content>> {
      let wrapped = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: content
      )
      let host = UIHostingController(rootView: wrapped)
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.translatesAutoresizingMaskIntoConstraints = false
      host.view.backgroundColor = .clear
      self.addChild(host)
      self.view.addSubview(host.view)
      return host
    }

    private func unmountSearchChrome() {
      if let barHost = self.searchBarHostController {
        barHost.willMove(toParent: nil)
        barHost.view.removeFromSuperview()
        barHost.removeFromParent()
        self.searchBarHostController = nil
      }
      if let bottomHost = self.searchBottomBarHostController {
        bottomHost.willMove(toParent: nil)
        bottomHost.view.removeFromSuperview()
        bottomHost.removeFromParent()
        self.searchBottomBarHostController = nil
      }
    }
  }

  private struct BlueskySharedGalleryHostSheet: View {
    let conversationTitle: String
    @Bindable var dataSource: BlueskyConversationDataSource
    let onJumpToMessage: (ChatSharedGalleryItem) -> Void
    let onOpenPostURI: (String) -> Void

    @State private var isLoadingOlder = false

    var body: some View {
      ChatSharedGalleryView(
        conversationTitle: conversationTitle,
        items: dataSource.sharedGalleryItems(),
        canLoadOlderHistory: dataSource.hasMoreMessages,
        isLoadingOlderHistory: isLoadingOlder,
        onLoadOlderHistory: {
          guard !isLoadingOlder else { return }
          isLoadingOlder = true
          Task {
            await dataSource.loadOlderMessagesPageForSearch()
            isLoadingOlder = false
          }
        },
        onJumpToMessage: onJumpToMessage,
        onOpenPostURI: onOpenPostURI
      )
    }
  }
#endif
