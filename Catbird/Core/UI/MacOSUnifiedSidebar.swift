#if os(macOS)
  import AppKit
  import NukeUI
  import OSLog
  import Petrel
  import SwiftData
  import SwiftUI

  /// Bridges StateInvalidationBus feed list events to an AsyncStream so the macOS sidebar
  /// stays live when feeds are pinned, unpinned, or reordered from elsewhere in the app.
  private final class MacOSFeedListObserver: StateInvalidationSubscriber {
    let continuation: AsyncStream<Void>.Continuation

    init(continuation: AsyncStream<Void>.Continuation) {
      self.continuation = continuation
    }

    func isInterestedIn(_ event: StateInvalidationEvent) -> Bool {
      if case .feedListChanged = event { return true }
      return false
    }

    func handleStateInvalidation(_ event: StateInvalidationEvent) async {
      continuation.yield()
    }
  }

  /// Unified macOS sidebar combining functional items (Timeline, Search, Notifications, Chat,
  /// Bookmarks, Profile) with feed navigation (Pinned, Saved) in a single List.
  struct MacOSUnifiedSidebar: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.catbirdTheme) private var theme

    @Binding var selection: SidebarItem?
    @Binding var resolvedFeedTitles: [String: String]
    var onSwitchAccount: () -> Void = {}
    var onOpenSettings: () -> Void = {}

    // Feed state
    @State private var viewModel: FeedsStartPageViewModel?
    @State private var pinnedFeeds: [String] = []
    @State private var savedFeeds: [String] = []
    @State private var feedURIs: [String: ATProtocolURI] = [:]

    private let logger = Logger(subsystem: "blue.catbird", category: "MacOSUnifiedSidebar")

    var body: some View {
      VStack(spacing: 0) {
        MacOSSidebarProfile(
          isSelected: selection == .profile,
          onTap: { selection = .profile },
          onSwitchAccount: onSwitchAccount,
          onOpenSettings: onOpenSettings
        )
        .padding(.horizontal, Space.sm)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.xs)

        List(selection: $selection) {
          // MARK: - Primary Navigation
          Section {
            ForEach(MacOSNavigationShortcut.sidebarRows) { destination in
              MacOSNavigationRow(shortcut: destination, isSelected: selection == destination.item)
            }
          }
          .listItemTint(theme.accentChrome)

          // MARK: - Pinned Feeds
          let pinned = pinnedFeedsFiltered
          if !pinned.isEmpty {
            Section("Pinned") {
              ForEach(pinned, id: \.self) { feedURI in
                feedRow(for: feedURI, isPinned: true)
              }
              .onMove { source, destination in
                movePinnedFeeds(from: source, to: destination)
              }
            }
            .listItemTint(theme.accentChrome)
          }

          // MARK: - Saved Feeds
          let saved = savedFeedsFiltered
          if !saved.isEmpty {
            Section("Saved") {
              ForEach(saved, id: \.self) { feedURI in
                feedRow(for: feedURI, isPinned: false)
              }
              .onMove { source, destination in
                moveSavedFeeds(from: source, to: destination)
              }
            }
            .listItemTint(theme.accentChrome)
          }
        }
        .listStyle(.sidebar)
        .tint(theme.accentChrome)
      }
      .task(id: appState.userDID) {
        feedURIs = [:]
        pinnedFeeds = []
        savedFeeds = []
        resolvedFeedTitles = [:]
        await observeFeedListChanges()
      }
    }

    // MARK: - Feed Row

    @ViewBuilder
    private func feedRow(for feedURI: String, isPinned: Bool) -> some View {
      if let uri = feedURIs[feedURI] {
        let item = SidebarItem.feed(Self.feedType(for: uri))
        Label {
          Text(resolvedFeedTitles[feedURI] ?? item.label)
            .lineLimit(1)
            .truncationMode(.tail)
        } icon: {
          if let avatarURL = feedAvatarURL(for: uri) {
            LazyImage(url: avatarURL) { state in
              if let image = state.image {
                image.resizable().scaledToFill()
              } else {
                Image(systemName: item.systemImage)
                  .foregroundStyle(theme.text(.secondary))
              }
            }
            .frame(width: IconSize.md, height: IconSize.md)
            .catbirdClip(.xs)
          } else {
            Image(systemName: item.systemImage)
          }
        }
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
        .tag(item)
        .contextMenu { feedContextMenu(for: uri, isPinned: isPinned) }
      }
    }

    @ViewBuilder
    private func feedContextMenu(for uri: ATProtocolURI, isPinned: Bool) -> some View {
      if isPinned {
        Button {
          Task { await updateFeedMembership(uri, to: .unpinned) }
        } label: {
          Label("Unpin Feed", systemImage: "pin.slash")
        }
      } else {
        Button {
          Task { await updateFeedMembership(uri, to: .pinned) }
        } label: {
          Label("Pin Feed", systemImage: "pin")
        }
      }

      if let webURL = feedWebURL(for: uri) {
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(webURL.absoluteString, forType: .string)
          appState.toastManager.show(
            ToastItem(
              message: String(localized: "Feed link copied", comment: "Toast shown when copying a feed URL on macOS."),
              icon: "link"
            )
          )
        } label: {
          Label("Copy Link", systemImage: "link")
        }
      }

      Divider()

      Button(role: .destructive) {
        Task { await removeFeed(uri) }
      } label: {
        Label("Remove Feed", systemImage: "trash")
      }
    }

    // MARK: - Feed Data

    private var pinnedFeedsFiltered: [String] {
      pinnedFeeds.filter { feedURIs[$0] != nil }
    }

    private var savedFeedsFiltered: [String] {
      let pinnedSet = Set(pinnedFeeds)
      return savedFeeds.filter { !pinnedSet.contains($0) && feedURIs[$0] != nil }
    }

    static func feedType(for uri: ATProtocolURI) -> FetchType {
      uri.collection == "app.bsky.graph.list" ? .list(uri) : .feed(uri)
    }

    private func feedDisplayName(for uri: ATProtocolURI) -> String {
      let name = viewModel?.feedGenerators[uri]?.displayName ?? viewModel?.listDetails[uri]?.name
      return SidebarItem.resolvedFeedTitle(for: Self.feedType(for: uri), cachedTitle: name)
    }

    private func feedAvatarURL(for uri: ATProtocolURI) -> URL? {
      let avatar = viewModel?.feedGenerators[uri]?.avatar ?? viewModel?.listDetails[uri]?.avatar
      return avatar.flatMap { URL(string: $0.uriString()) }
    }

    private func feedWebURL(for uri: ATProtocolURI) -> URL? {
      guard !uri.authority.isEmpty, let rkey = uri.recordKey else { return nil }
      let segment = uri.collection == "app.bsky.graph.list" ? "lists" : "feed"
      return URL(string: "https://bsky.app/profile/\(uri.authority)/\(segment)/\(rkey)")
    }
  }

  // MARK: - Feed Reordering & Membership Persistence

  extension MacOSUnifiedSidebar {

    /// Merges a reordered slice of visible feeds back into the full feed array while preserving
    /// the exact index of every hidden entry (such as `following`/Timeline in pinned feeds, so
    /// dragging custom feeds never changes the account's default first feed).
    static func mergingReorderedVisibleFeeds(
      _ reorderedVisible: [String],
      into fullList: [String],
      isHidden: (String) -> Bool
    ) -> [String] {
      var visibleIterator = reorderedVisible.makeIterator()
      var merged: [String] = []
      merged.reserveCapacity(max(fullList.count, reorderedVisible.count))

      for item in fullList {
        if isHidden(item) {
          merged.append(item)
        } else if let nextVisible = visibleIterator.next() {
          merged.append(nextVisible)
        }
      }
      while let remaining = visibleIterator.next() {
        merged.append(remaining)
      }
      return merged
    }

    private func movePinnedFeeds(from source: IndexSet, to destination: Int) {
      var filtered = pinnedFeedsFiltered
      filtered.move(fromOffsets: source, toOffset: destination)
      pinnedFeeds = Self.mergingReorderedVisibleFeeds(
        filtered,
        into: pinnedFeeds,
        isHidden: { feedURIs[$0] == nil }
      )
      let requested = pinnedFeeds
      Task { await persistPinnedOrder(requested) }
    }

    private func moveSavedFeeds(from source: IndexSet, to destination: Int) {
      var filtered = savedFeedsFiltered
      filtered.move(fromOffsets: source, toOffset: destination)
      let pinnedSet = Set(pinnedFeeds)
      savedFeeds = Self.mergingReorderedVisibleFeeds(
        filtered,
        into: savedFeeds,
        isHidden: { pinnedSet.contains($0) || feedURIs[$0] == nil }
      )
      let requested = savedFeeds
      Task { await persistSavedOrder(requested) }
    }

    @MainActor
    private func persistPinnedOrder(_ order: [String]) async {
      let actions = appState.feedLibraryActions
      do {
        try await actions.reorderPinned(order)
        logger.debug("Persisted macOS pinned feed order (\(order.count) items)")
      } catch {
        logger.error("Failed to persist pinned feed order on macOS: \(error.localizedDescription)")
        await reloadFeeds()
      }
    }

    @MainActor
    private func persistSavedOrder(_ order: [String]) async {
      let actions = appState.feedLibraryActions
      do {
        try await actions.reorderSaved(order)
        logger.debug("Persisted macOS saved feed order (\(order.count) items)")
      } catch {
        logger.error("Failed to persist saved feed order on macOS: \(error.localizedDescription)")
        await reloadFeeds()
      }
    }

    @MainActor
    private func updateFeedMembership(_ uri: ATProtocolURI, to destination: FeedLibraryDestination) async {
      let actions = appState.feedLibraryActions
      do {
        _ = try await actions.add(uri, to: destination)
        await reloadFeeds()
      } catch {
        logger.error("Failed to update feed membership on macOS: \(error.localizedDescription)")
      }
    }

    @MainActor
    private func removeFeed(_ uri: ATProtocolURI) async {
      let actions = appState.feedLibraryActions
      do {
        try await actions.remove(uri)
        if case .feed(let currentType) = selection {
          switch currentType {
          case .feed(let selectedURI) where selectedURI == uri,
            .list(let selectedURI) where selectedURI == uri:
            selection = .feed(.timeline)
          default:
            break
          }
        }
        await reloadFeeds()
      } catch {
        logger.error("Failed to remove feed on macOS: \(error.localizedDescription)")
      }
    }

    // MARK: - Initialization & Live Sync

    @MainActor
    private func initializeFeeds() async {
      let source = FeedsStartPageViewModel(appState: appState)
      viewModel = source
      // Initialization already updates preferences and publishes the widget feed snapshot.
      await source.initializeWithModelContext(modelContext)
      guard !Task.isCancelled, viewModel === source else { return }
      applyLoadedFeeds(from: source)
      logger.debug("Loaded \(pinnedFeeds.count) pinned, \(savedFeeds.count) saved feeds")
    }

    @MainActor
    private func reloadFeeds() async {
      guard let source = viewModel else {
        await initializeFeeds()
        return
      }
      await source.updateCaches()
      guard !Task.isCancelled, viewModel === source else { return }
      applyLoadedFeeds(from: source)
    }

    @MainActor
    private func applyLoadedFeeds(from source: FeedsStartPageViewModel) {
      if pinnedFeeds != source.cachedPinnedFeeds { pinnedFeeds = source.cachedPinnedFeeds }
      if savedFeeds != source.cachedSavedFeeds { savedFeeds = source.cachedSavedFeeds }
      // Parse each distinct destination once per preference update, not on every selection change.
      var destinations: [String: ATProtocolURI] = [:]
      for value in Set(pinnedFeeds + savedFeeds) where !SystemFeedTypes.isTimelineFeed(value) {
        destinations[value] = feedURIs[value] ?? (try? ATProtocolURI(uriString: value))
      }
      if feedURIs != destinations { feedURIs = destinations }
      let titles = destinations.mapValues { feedDisplayName(for: $0) }
      if resolvedFeedTitles != titles { resolvedFeedTitles = titles }
    }

    @MainActor
    private func observeFeedListChanges() async {
      let bus = appState.stateInvalidationBus
      let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
      let observer = MacOSFeedListObserver(continuation: continuation)
      bus.subscribe(observer)
      defer {
        bus.unsubscribe(observer)
        continuation.finish()
      }
      // Buffer changes during the initial request as well as subsequent refreshes.
      await initializeFeeds()
      for await _ in stream {
        guard !Task.isCancelled else { break }
        await reloadFeeds()
      }
    }
  }
#endif
