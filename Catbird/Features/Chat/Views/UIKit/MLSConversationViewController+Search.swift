#if os(iOS)
  import CatbirdMLSCore
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - In-Chat Search & Shared Media Gallery

  extension MLSConversationViewController {
    func presentInChatSearch(initialQuery: String = "") {
      self.searchState.present(initialQuery: initialQuery)
      self.mountSearchChromeIfNeeded()
      self.collectionViewController?.composerView?.isHidden = true
      if !initialQuery.isEmpty {
        self.scheduleMLSSearch(query: initialQuery)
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
      let dataSource = self.controller.dataSource
      let coordinator = self.appState.mlsCoordinator
      let title = self.headerTitle
      let galleryHost = MLSSharedGalleryHostSheet(
        conversationTitle: title,
        loadItems: {
          guard let dataSource else { return [] }
          return await dataSource.loadSharedGalleryItems(coordinator: coordinator)
        },
        onJumpToMessage: { [weak self] item in
          self?.jumpToMessage(id: item.messageID, seq: item.seq)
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
      guard let jump = ChatMessageJumpTargetStore.shared.consumePendingJump(for: self.conversationId) else {
        return
      }
      self.jumpToMessage(id: jump.messageID, seq: jump.seq)
    }

    func jumpToMessage(id messageID: String, seq: Int64?) {
      Task { @MainActor [weak self] in
        guard let self, let dataSource = self.controller.dataSource else { return }
        let loaded = await dataSource.ensureMessageLoaded(id: messageID, seq: seq)
        guard loaded else { return }
        self.collectionViewController?.scrollToMessageWithSearchHighlight(id: messageID)
      }
    }

    private func scheduleMLSSearch(query: String) {
      self.searchTask?.cancel()
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        self.searchState.clearQuery()
        return
      }
      self.searchState.isSearching = true
      self.searchTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(120))
        guard let self, !Task.isCancelled else { return }
        guard let dataSource = self.controller.dataSource else {
          self.searchState.isSearching = false
          return
        }
        let matches = await dataSource.searchMessages(
          query: trimmed,
          coordinator: self.appState.mlsCoordinator
        )
        guard !Task.isCancelled else { return }
        self.searchState.isSearching = false
        self.searchState.updateMatches(matches)
        if let first = self.searchState.currentMatch {
          self.jumpToMessage(id: first.messageID, seq: first.seq)
        }
      }
    }

    private func mountSearchChromeIfNeeded() {
      if self.searchBarHostController == nil {
        let bar = ChatInlineSearchBar(
          state: self.searchState,
          onQueryChanged: { [weak self] query in
            self?.scheduleMLSSearch(query: query)
          },
          onStepPrevious: { [weak self] in
            if let match = self?.searchState.stepPrevious() {
              self?.jumpToMessage(id: match.messageID, seq: match.seq)
            }
          },
          onStepNext: { [weak self] in
            if let match = self?.searchState.stepNext() {
              self?.jumpToMessage(id: match.messageID, seq: match.seq)
            }
          },
          onDone: { [weak self] in
            self?.dismissInChatSearch()
          }
        )
        let wrapped = CatbirdLeafRootView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment,
          content: bar
        )
        let host = UIHostingController(rootView: wrapped)
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        self.addChild(host)
        self.view.addSubview(host.view)
        NSLayoutConstraint.activate([
          host.view.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
          host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
          host.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor)
        ])
        host.didMove(toParent: self)
        self.searchBarHostController = host
      }

      if self.searchBottomBarHostController == nil {
        let bottomBar = ChatSearchBottomBar(
          onJumpToLatest: { [weak self] in
            self?.collectionViewController?.scrollToLatestMessageFromSearch()
          },
          onOpenSharedGallery: { [weak self] in
            self?.presentSharedMediaGallery()
          }
        )
        let wrapped = CatbirdLeafRootView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment,
          content: bottomBar
        )
        let host = UIHostingController(rootView: wrapped)
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        self.addChild(host)
        self.view.addSubview(host.view)
        NSLayoutConstraint.activate([
          host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
          host.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
          host.view.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor)
        ])
        host.didMove(toParent: self)
        self.searchBottomBarHostController = host
      }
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

  /// Async wrapper loading MLS indexed media items into `ChatSharedGalleryView`.
  private struct MLSSharedGalleryHostSheet: View {
    let conversationTitle: String
    let loadItems: () async -> [ChatSharedGalleryItem]
    let onJumpToMessage: (ChatSharedGalleryItem) -> Void
    let onOpenPostURI: (String) -> Void

    @State private var items: [ChatSharedGalleryItem] = []
    @State private var isLoading = true

    var body: some View {
      ChatSharedGalleryView(
        conversationTitle: conversationTitle,
        items: items,
        isLoading: isLoading,
        onJumpToMessage: onJumpToMessage,
        onOpenPostURI: onOpenPostURI
      )
      .task {
        isLoading = true
        items = await loadItems()
        isLoading = false
      }
    }
  }
#endif
