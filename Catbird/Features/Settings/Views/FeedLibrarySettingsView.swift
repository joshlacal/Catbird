import SwiftUI
import Petrel

/// Settings uses the same account-owned library actions as feed discovery.
struct FeedLibrarySettingsView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @AppStorage(FeedsDrawerPreferences.showCirclesEntryKey)
  private var showCirclesEntry: Bool = FeedsDrawerPreferences.defaultShowCirclesEntry
  @AppStorage(FeedsDrawerPreferences.showDefaultFeedHeroKey)
  private var showDefaultFeedHero: Bool = FeedsDrawerPreferences.defaultShowDefaultFeedHero
  var initialFocus: SettingsControlID?
  @State private var isLoading = true
  @State private var names: [String: String] = [:]
  @State private var creators: [String: String] = [:]
  @State private var actionError: String?
  @State private var pendingRemoval: String?
  private var actions: FeedLibraryActions { appState.feedLibraryActions }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus, isReady: !isLoading) {
      SettingsScopeSection()
      Section {
        Toggle("Show Default Feed Banner", isOn: $showDefaultFeedHero)
          .accessibilityIdentifier("settings.feeds.showDefaultFeedHero")
        if FeedsDrawerCirclesPolicy.showsSettingsToggle(isCirclesAvailable: appState.circlesOffered) {
          Toggle("Show Circles in Feeds Menu", isOn: $showCirclesEntry)
            .accessibilityIdentifier("settings.feeds.showCirclesEntry")
        }
      } header: {
        Text("Feeds Menu")
      } footer: {
        Text("Turn off the Default Feed banner to show all pinned feeds in the grid or list. These choices apply to all accounts on this device.")
      }
      Section {
        if isLoading { ProgressView("Loading feed library…") }
        if let error = actions.refreshError {
          CatbirdNotice(tone: .danger, message: Text(error), actionTitle: Text("Retry Loading")) { Task { await load() } }
          .catbirdNoticeRow()
        }
        if let actionError {
          CatbirdNotice(
            tone: .danger, title: Text("Couldn’t Update Library"), message: Text(actionError),
            onDismiss: { self.actionError = nil }
          )
          .catbirdNoticeRow()
        }
        if !isLoading && actions.pinnedFeeds.isEmpty && actions.savedFeeds.isEmpty && actions.refreshError == nil {
          Text("No feeds in this account’s library.").foregroundStyle(.secondary)
        }
      }
      Section {
        ForEach(actions.pinnedFeeds, id: \.self) { uri in libraryRow(uri, pinned: true) }
          .onMove { offsets, destination in
            var reordered = actions.pinnedFeeds
            reordered.move(fromOffsets: offsets, toOffset: destination)
            perform { try await actions.reorderPinned(reordered) }
          }
      } header: { Text("Pinned Feeds") } footer: {
        Text("The first pinned feed is your default. Use Edit to reorder, or choose Make Default in a feed’s menu. Timeline stays pinned.")
      }.settingsControl(.init(rawValue: "feed.feedLibrary"))
        .disabled(isOrdering)
      Section {
        ForEach(actions.savedFeeds, id: \.self) { uri in libraryRow(uri, pinned: false) }
      } header: { Text("Saved Feeds") } footer: {
        Text("Saved feeds stay in your library. Pin a feed to add it to the start page without replacing your default.")
      }
      orderFeedback
    }
    .navigationTitle("Feed Library")
    .modifier(FeedLibraryEditChrome(isDisabled: isLoading || isOrdering))
    .task(id: appState.userDID) { await load() }
    .confirmationDialog(
      "Remove from Library?",
      isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
      titleVisibility: .visible
    ) {
      Button("Remove from Library", role: .destructive) {
        guard let raw = pendingRemoval, let uri = try? ATProtocolURI(uriString: raw) else { return }
        pendingRemoval = nil
        perform { try await actions.remove(uri) }
      }
      Button("Cancel", role: .cancel) { pendingRemoval = nil }
    } message: {
      if let raw = pendingRemoval {
        Text("\(title(raw)) will be removed from your saved and pinned feeds. You can add it again later.")
      }
    }
  }

  /// Runs a library change and shows a failure instead of dropping it. A change kept for
  /// later sync is not a failure: the row shows its pending state.
  private func perform(_ work: @escaping @MainActor () async throws -> Void) {
    Task { @MainActor in
      do {
        try await work()
        actionError = nil
      } catch FeedLibraryActionError.pendingSync(_) {
        actionError = nil
      } catch is CancellationError {
        return
      } catch {
        actionError = UserFacingError.message(for: error, action: "update your feed library")
          ?? String(localized: "Couldn’t update your feed library. Try again.", comment: "Feed library settings error")
      }
    }
  }

  private var isOrdering: Bool { actions.orderState == .saving }
  private func title(_ uri: String) -> String {
    if SystemFeedTypes.isTimelineFeed(uri) { return "Timeline" }
    if let name = names[uri] { return name }
    if isLoading { return "Loading…" }
    return isList(uri) ? "List" : "Custom Feed"
  }

  private func isList(_ uri: String) -> Bool { uri.contains("/app.bsky.graph.list/") }

  private func libraryRow(_ raw: String, pinned: Bool) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
    HStack {
        VStack(alignment: .leading, spacing: Space.xs) {
        Text(title(raw))
        if pinned && actions.pinnedFeeds.first == raw { Text("Default Feed").appFont(AppTextRole.caption).foregroundStyle(.secondary) }
        if let creator = creators[raw] { Text(creator).appFont(AppTextRole.caption).foregroundStyle(.secondary) }
      }
      Spacer()
      Menu {
        Button("Open Feed") { open(raw) }
        if pinned && actions.pinnedFeeds.first != raw {
          Button("Make Default") {
            perform { try await actions.reorderPinned([raw] + actions.pinnedFeeds.filter { $0 != raw }) }
          }
        }
        if let uri = try? ATProtocolURI(uriString: raw), !SystemFeedTypes.isTimelineFeed(raw) {
          Button(pinned ? "Unpin to Saved" : "Pin to Start Page") {
            perform { _ = try await actions.add(uri, to: pinned ? .unpinned : .pinned) }
          }
          Button("Remove from Library", role: .destructive) { pendingRemoval = raw }
          if case .pendingSync = actions.state(for: uri) {
            Button("Retry Sync") { perform { try await actions.retry(uri) } }
          }
          if case .failed = actions.state(for: uri) {
            Button("Retry") { perform { try await actions.retry(uri) } }
          }
        }
      } label: { Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44) }
        .accessibilityLabel("Manage \(title(raw))")
    }
      if let uri = try? ATProtocolURI(uriString: raw) {
        switch actions.state(for: uri) {
        case .saving: ProgressView("Saving…").appFont(AppTextRole.caption)
        case .pendingSync: Text("Saved on this device · Sync pending").appFont(AppTextRole.caption).foregroundStyle(.secondary)
        case .failed(let error): CatbirdNotice(tone: .danger, message: Text(error))
        default: EmptyView()
        }
      }
    }
  }

  @ViewBuilder private var orderFeedback: some View {
    switch actions.orderState {
    case .saving: Section { ProgressView("Saving feed order…") }
    case .pendingSync(let message), .failed(let message):
      Section {
        Text(message).foregroundStyle(.secondary)
        Button("Retry Saving Order") { perform { try await actions.retryPinnedOrder() } }
      }
    default: EmptyView()
    }
  }

  private func open(_ raw: String) {
    if SystemFeedTypes.isTimelineFeed(raw) { sceneContext.navigationManager.navigate(to: .timeline) } else if let uri = try? ATProtocolURI(uriString: raw) {
      sceneContext.navigationManager.navigate(to: isList(raw) ? .listFeed(uri) : .feed(uri))
    }
  }

  private func load() async {
    let did = appState.userDID
    isLoading = true
    defer { isLoading = false }
    await actions.refresh()
    guard !Task.isCancelled, appState.userDID == did, let client = appState.atProtoClient else { return }
    let library = actions.pinnedFeeds + actions.savedFeeds
    let uris = library
      .filter { $0.contains("/app.bsky.feed.generator/") }.compactMap { try? ATProtocolURI(uriString: $0) }
    for start in stride(from: 0, to: uris.count, by: 25) {
      do {
        let batch = Array(uris[start..<min(start + 25, uris.count)])
        let response = try await client.app.bsky.feed.getFeedGenerators(input: .init(feeds: batch))
        guard !Task.isCancelled, appState.userDID == did else { return }
        let feeds = response.data?.feeds ?? []
        appState.feedGeneratorInfoCache.store(feeds)
        for feed in feeds {
          names[feed.uri.uriString()] = feed.displayName
          creators[feed.uri.uriString()] = "By @" + feed.creator.handle.description
        }
      } catch { break }
    }
    for raw in library where isList(raw) && names[raw] == nil {
      guard let uri = try? ATProtocolURI(uriString: raw) else { continue }
      do {
        let response = try await client.app.bsky.graph.getList(input: .init(list: uri, limit: 1))
        guard !Task.isCancelled, appState.userDID == did else { return }
        if let list = response.data?.list {
          names[raw] = list.name
          creators[raw] = "List by @" + list.creator.handle.description
        }
      } catch is CancellationError { return } catch { continue }
    }
  }
}

/// iOS reorders pinned feeds through an Edit button; macOS lists reorder by dragging.
private struct FeedLibraryEditChrome: ViewModifier {
  let isDisabled: Bool

  func body(content: Content) -> some View {
    #if os(iOS)
    content
      .toolbarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .primaryAction) { EditButton().disabled(isDisabled) } }
    #else
    content
    #endif
  }
}
