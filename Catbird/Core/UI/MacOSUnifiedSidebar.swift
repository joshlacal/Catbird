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
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme

  @Binding var selection: SidebarItem?
  @Binding var resolvedFeedTitles: [String: String]
  var onSwitchAccount: () -> Void = {}
  var onOpenSettings: () -> Void = {}

  // Feed state
  @State private var viewModel: FeedsStartPageViewModel?
  @State private var feedActions: FeedLibraryActions?
  @State private var pinnedFeeds: [String] = []
  @State private var savedFeeds: [String] = []
  @State private var isLoaded = false

  // Profile state for the pinned header
  @State private var profile: AppBskyActorDefs.ProfileViewDetailed?

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSUnifiedSidebar")

  var body: some View {
    VStack(spacing: 0) {
      let cachedAccount = appStateManager.authentication.getCachedProfileData(for: appState.userDID)
      MacOSSidebarProfileHeader(
        profile: profile,
        fallbackDisplayName: appState.currentUserProfile?.displayName ?? cachedAccount?.displayName,
        fallbackHandle: appState.currentUserProfile?.handle.description ?? cachedAccount?.handle,
        fallbackAvatarURL: appState.currentUserProfile?.finalAvatarURL() ?? cachedAccount?.avatarURL,
        fallbackDID: appState.userDID,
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
          Label("Timeline", systemImage: "house")
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
            .tag(SidebarItem.feed(.timeline))

          Label("Search", systemImage: "magnifyingglass")
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
            .tag(SidebarItem.search)

          notificationsRow

          chatRow

          Label("Bookmarks", systemImage: "bookmark")
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
            .tag(SidebarItem.bookmarks)
        }
        .listItemTint(theme.accentChrome)

        // MARK: - Pinned Feeds
        if !pinnedFeedsFiltered.isEmpty {
          Section("Pinned") {
            ForEach(pinnedFeedsFiltered, id: \.self) { feedURI in
              feedRow(for: feedURI, isPinned: true)
            }
            .onMove { source, destination in
              movePinnedFeeds(from: source, to: destination)
            }
          }
          .listItemTint(theme.accentChrome)
        }

        // MARK: - Saved Feeds
        if !savedFeedsFiltered.isEmpty {
          Section("Saved") {
            ForEach(savedFeedsFiltered, id: \.self) { feedURI in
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
      isLoaded = false
      profile = nil
      feedActions = FeedLibraryActions(appState: appState)
      async let feeds: Void = initializeFeeds()
      async let userProfile: Void = loadUserProfile()
      _ = await (feeds, userProfile)
      await observeFeedListChanges()
    }
  }

  // MARK: - Notification Row

  private var notificationsRow: some View {
    HStack(spacing: Space.sm) {
      Label("Notifications", systemImage: "bell")
      Spacer(minLength: Space.xs)
      if appState.notificationManager.unreadCount > 0 {
        CatbirdBadge(
          Text(appState.notificationManager.unreadCount, format: .number),
          tone: .danger
        )
      }
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .contentShape(Rectangle())
    .tag(SidebarItem.notifications)
  }

  // MARK: - Chat Row

  private var chatRow: some View {
    HStack(spacing: Space.sm) {
      Label("Chat", systemImage: "bubble.left.and.bubble.right")
      Spacer(minLength: Space.xs)
      if appState.totalMessagesUnreadCount > 0 {
        CatbirdBadge(
          Text(appState.totalMessagesUnreadCount, format: .number),
          tone: .danger
        )
      }
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .contentShape(Rectangle())
    .tag(SidebarItem.chat)
  }

  // MARK: - Feed Row

  @ViewBuilder
  private func feedRow(for feedURI: String, isPinned: Bool) -> some View {
    let name = feedDisplayName(for: feedURI)

    Label {
      Text(name)
        .lineLimit(1)
        .truncationMode(.tail)
    } icon: {
      if let avatarURL = feedAvatarURL(for: feedURI) {
        LazyImage(url: avatarURL) { state in
          if let image = state.image {
            image
              .resizable()
              .aspectRatio(contentMode: .fill)
          } else {
            Image(systemName: feedIcon(for: feedURI))
              .foregroundStyle(theme.text(.secondary))
          }
        }
        .frame(width: IconSize.md, height: IconSize.md)
        .catbirdClip(.xs)
      } else {
        Image(systemName: feedIcon(for: feedURI))
      }
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .contentShape(Rectangle())
    .tag(feedTag(for: feedURI))
    .contextMenu {
      feedContextMenu(for: feedURI, isPinned: isPinned)
    }
  }

  @ViewBuilder
  private func feedContextMenu(for feedURI: String, isPinned: Bool) -> some View {
    if let uri = try? ATProtocolURI(uriString: feedURI) {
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
  }

  // MARK: - Feed Data

  private var pinnedFeedsFiltered: [String] {
    pinnedFeeds.filter { !SystemFeedTypes.isTimelineFeed($0) }
  }

  private var savedFeedsFiltered: [String] {
    let pinnedSet = Set(pinnedFeeds)
    return savedFeeds.filter { !pinnedSet.contains($0) && !SystemFeedTypes.isTimelineFeed($0) }
  }

  private func feedTag(for feedURI: String) -> SidebarItem {
    if SystemFeedTypes.isTimelineFeed(feedURI) {
      return .feed(.timeline)
    }
    guard let uri = try? ATProtocolURI(uriString: feedURI) else {
      return .feed(.timeline)
    }
    if feedURI.contains("/app.bsky.graph.list/") {
      return .feed(.list(uri))
    }
    return .feed(.feed(uri))
  }

  private func feedDisplayName(for feedURI: String) -> String {
    if SystemFeedTypes.isTimelineFeed(feedURI) {
      return String(localized: "Timeline", comment: "Display name for the primary Following timeline feed.")
    }
    if let uri = try? ATProtocolURI(uriString: feedURI) {
      if let generator = viewModel?.feedGenerators[uri] { return generator.displayName }
      if let list = viewModel?.listDetails[uri] { return list.name }
      if let cached = FetchType.lookupCachedGeneratorName(for: uri), !cached.isEmpty {
        return cached
      }
      if let rkey = uri.recordKey, !rkey.isEmpty {
        return rkey
      }
    }
    return String(localized: "Feed", comment: "Fallback display name for an unnamed custom feed.")
  }

  private func feedIcon(for feedURI: String) -> String {
    if feedURI.contains("/app.bsky.graph.list/") { return "list.bullet" }
    return "number"
  }

  private func feedAvatarURL(for feedURI: String) -> URL? {
    guard let vm = viewModel, let uri = try? ATProtocolURI(uriString: feedURI) else { return nil }
    if let generator = vm.feedGenerators[uri], let avatarURI = generator.avatar {
      return URL(string: avatarURI.uriString())
    }
    if let list = vm.listDetails[uri], let avatarURI = list.avatar {
      return URL(string: avatarURI.uriString())
    }
    return nil
  }

  private func feedWebURL(for uri: ATProtocolURI) -> URL? {
    guard !uri.authority.isEmpty, let rkey = uri.recordKey else { return nil }
    let segment = uri.collection == "app.bsky.graph.list" ? "lists" : "feed"
    return URL(string: "https://bsky.app/profile/\(uri.authority)/\(segment)/\(rkey)")
  }

  // MARK: - Feed Reordering & Membership Persistence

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
      isHidden: { SystemFeedTypes.isTimelineFeed($0) }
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
      isHidden: { pinnedSet.contains($0) || SystemFeedTypes.isTimelineFeed($0) }
    )
    let requested = savedFeeds
    Task { await persistSavedOrder(requested) }
  }

  @MainActor
  private func persistPinnedOrder(_ order: [String]) async {
    let actions = feedActions ?? FeedLibraryActions(appState: appState)
    feedActions = actions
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
    let actions = feedActions ?? FeedLibraryActions(appState: appState)
    feedActions = actions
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
    let actions = feedActions ?? FeedLibraryActions(appState: appState)
    feedActions = actions
    do {
      _ = try await actions.add(uri, to: destination)
      await reloadFeeds()
    } catch {
      logger.error("Failed to update feed membership on macOS: \(error.localizedDescription)")
    }
  }

  @MainActor
  private func removeFeed(_ uri: ATProtocolURI) async {
    let actions = feedActions ?? FeedLibraryActions(appState: appState)
    feedActions = actions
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
    guard !isLoaded else { return }
    let vm = FeedsStartPageViewModel(appState: appState)
    viewModel = vm
    await vm.initializeWithModelContext(modelContext)
    await vm.updateCaches()
    applyLoadedFeeds(from: vm)
    isLoaded = true
    logger.debug("Loaded \(pinnedFeeds.count) pinned, \(savedFeeds.count) saved feeds")
  }

  @MainActor
  private func reloadFeeds() async {
    guard let vm = viewModel else {
      isLoaded = false
      await initializeFeeds()
      return
    }
    await vm.updateCaches()
    applyLoadedFeeds(from: vm)
  }

  @MainActor
  private func applyLoadedFeeds(from vm: FeedsStartPageViewModel) {
    pinnedFeeds = vm.cachedPinnedFeeds
    savedFeeds = vm.cachedSavedFeeds
    var titles = resolvedFeedTitles
    for uriString in pinnedFeeds + savedFeeds {
      guard !SystemFeedTypes.isTimelineFeed(uriString) else { continue }
      let name = feedDisplayName(for: uriString)
      if !name.isEmpty {
        titles[uriString] = name
      }
    }
    resolvedFeedTitles = titles
  }

  private func observeFeedListChanges() async {
    let bus = appState.stateInvalidationBus
    let stream = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let observer = MacOSFeedListObserver(continuation: continuation)
      bus.subscribe(observer)
      continuation.onTermination = { _ in
        bus.unsubscribe(observer)
      }
    }
    for await _ in stream {
      guard !Task.isCancelled else { break }
      await reloadFeeds()
    }
  }

  @MainActor
  private func loadUserProfile() async {
    guard let client = appState.atProtoClient else { return }
    let did = appState.userDID
    guard !did.isEmpty else { return }

    do {
      let (code, data) = try await client.app.bsky.actor.getProfile(
        input: .init(actor: ATIdentifier(string: did))
      )
      if code == 200, let data, appState.userDID == did {
        profile = data
      }
    } catch {
      logger.error("Failed to load user profile: \(error)")
    }
  }
}
#endif
