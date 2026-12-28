import Accessibility
import NukeUI
import OSLog
import Petrel
import SwiftUI

enum ListDetailTab: String, CaseIterable {
  case feed = "Posts"
  case members = "People"

  var title: LocalizedStringResource {
    switch self {
    case .feed:
      return LocalizedStringResource("Posts", comment: "Segmented tab title showing posts from members of a list.")
    case .members:
      return LocalizedStringResource("People", comment: "Segmented tab title showing accounts on a list.")
    }
  }
}

@MainActor
@Observable
final class ListDetailViewModel {
  struct PendingMemberRemoval: Identifiable, Equatable {
    let id: UUID
    let member: AppBskyActorDefs.ProfileView
    let index: Int
    let listItemURI: ATProtocolURI?

    init(
      id: UUID = UUID(),
      member: AppBskyActorDefs.ProfileView,
      index: Int,
      listItemURI: ATProtocolURI?
    ) {
      self.id = id
      self.member = member
      self.index = index
      self.listItemURI = listItemURI
    }

    static func == (lhs: PendingMemberRemoval, rhs: PendingMemberRemoval) -> Bool {
      lhs.id == rhs.id && lhs.member.did == rhs.member.did
    }
  }

  // MARK: - Properties
  
  private let appState: AppState
  let listURI: ATProtocolURI
  private let undoDuration: Duration
  private let logger = Logger(subsystem: "blue.catbird", category: "ListDetailView")
  
  // Core data
  var listDetails: AppBskyGraphDefs.ListView?
  var members: [AppBskyActorDefs.ProfileView] = []
  private(set) var optedOutDIDs: Set<DID> = []
  private var memberItemURIs: [String: ATProtocolURI] = [:]
  private(set) var pendingRemoval: PendingMemberRemoval?
  @ObservationIgnored private var pendingRemovalTask: Task<Void, Never>?
  
  // State
  var isLoading = false
  var isLoadingMoreMembers = false
  var hasMoreMembers = true
  private var membersCursor: String?
  var errorMessage: String?
  var showingError = false
  var selectedTab: ListDetailTab = .feed
  // MARK: - Computed Properties
  
  var isOwnList: Bool {
    guard let listDetails = listDetails else { return false }
    return listDetails.creator.did.didString() == appState.userDID
  }

  /// Only curated lists have a post feed; moderation lists are just a set of accounts.
  var hasPostsFeed: Bool {
    listDetails?.purpose == .appbskygraphdefscuratelist
  }

  /// Nobody is shown because the first page is still to come, not because the list is empty.
  var isWaitingForMembers: Bool {
    members.isEmpty && (isLoading || isLoadingMoreMembers || (errorMessage == nil && hasMoreMembers))
  }
  
  // MARK: - Initialization
  
  init?(listURIString: String, appState: AppState, undoDuration: Duration = .seconds(5)) {
    guard let uri = try? ATProtocolURI(uriString: listURIString) else {
      return nil
    }
    self.listURI = uri
    self.appState = appState
    self.undoDuration = undoDuration
  }
  
  // MARK: - Data Loading

  @MainActor
  func loadInitialData() async {
    guard !isLoading else { return }

    isLoading = true
    errorMessage = nil

    do {
      let page = try await appState.listManager.getListPage(listURI.description, cursor: nil, limit: 50)
      listDetails = page.list
      applyFirstMembersPage(page)

      logger.info("Loaded list data: \(self.listDetails?.name ?? "unknown")")
    } catch {
      logger.error("Failed to load list data: \(error.localizedDescription)")
      if members.isEmpty && listDetails == nil {
        // The page itself shows what went wrong.
        errorMessage = ListError.loadFailureReason(error)
      } else if let message = UserFacingError.message(
        for: error,
        action: String(localized: "load this list", comment: "Action phrase when loading list details fails")
      ) {
        errorMessage = message
        showingError = true
      }
    }

    isLoading = false
  }

  @MainActor
  func loadInitialMembers() async {
    guard !isLoadingMoreMembers else { return }
    isLoadingMoreMembers = true
    errorMessage = nil
    defer { isLoadingMoreMembers = false }
    membersCursor = nil
    hasMoreMembers = true
    do {
      let page = try await appState.listManager.getListPage(listURI.description, cursor: nil, limit: 50)
      listDetails = page.list
      applyFirstMembersPage(page)
    } catch {
      logger.error("Failed to load initial members: \(error.localizedDescription)")
      if members.isEmpty {
        // The page itself shows what went wrong.
        errorMessage = ListError.loadFailureReason(error)
      } else if let message = UserFacingError.message(
        for: error,
        action: String(localized: "load list members", comment: "Action phrase when loading initial list members fails")
      ) {
        errorMessage = message
        showingError = true
      }
    }
  }

  @MainActor
  func loadMoreMembersIfNeeded() async {
    guard !isLoadingMoreMembers, hasMoreMembers, !isLoading else { return }
    isLoadingMoreMembers = true
    defer { isLoadingMoreMembers = false }

    do {
      let page = try await appState.listManager.getListPage(
        listURI.description,
        cursor: membersCursor,
        limit: 50
      )
      listDetails = page.list
      let existingDIDs = Set(members.map(\.did))
      let newMembers = page.members.filter { !existingDIDs.contains($0.did) }
      members.append(contentsOf: newMembers)
      for item in page.items {
        memberItemURIs[item.subject.did.didString()] = item.uri
        if item.subjectOptedOut == true { optedOutDIDs.insert(item.subject.did) }
      }
      membersCursor = page.cursor
      hasMoreMembers = page.cursor != nil && !page.items.isEmpty
    } catch {
      logger.error("Failed to load more members: \(error.localizedDescription)")
    }
  }

  /// Re-reads cached details so edits made on a pushed screen show up when returning.
  @MainActor
  func reloadDetailsFromCache() async {
    guard !isLoading, listDetails != nil else { return }
    if let details = try? await appState.listManager.getListDetails(listURI.description) {
      listDetails = details
    }
  }

  @MainActor
  func refreshData() async {
    flushPendingRemoval()
    let shouldRefreshMembers = !hasPostsFeed || selectedTab == .members || !members.isEmpty
    do {
      if shouldRefreshMembers {
        let page = try await appState.listManager.getListPage(listURI.description, cursor: nil, limit: 50)
        listDetails = page.list
        applyFirstMembersPage(page)
      } else {
        listDetails = try await appState.listManager.getListDetails(listURI.description, forceRefresh: true)
      }
      errorMessage = nil
      logger.info("Refreshed list data")
    } catch {
      logger.error("Failed to refresh list data: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "refresh this list", comment: "Action phrase when refreshing list details fails")
      ) {
        errorMessage = message
        showingError = true
      }
    }
  }
  // MARK: - Member Actions

  /// Removes a member from the UI immediately and holds the network delete for `undoDuration`
  /// so the user can undo an accidental removal.
  @MainActor
  func stageMemberRemoval(_ member: AppBskyActorDefs.ProfileView) {
    flushPendingRemoval()
    guard let index = members.firstIndex(where: { $0.did == member.did }) else { return }

    members.remove(at: index)
    let didString = member.did.didString()
    let knownItemURI = memberItemURIs.removeValue(forKey: didString)
    if let currentCount = listDetails?.listItemCount {
      listDetails = listDetails?.updatingListItemCount(max(0, currentCount - 1))
    }

    let pending = PendingMemberRemoval(
      member: member,
      index: index,
      listItemURI: knownItemURI
    )
    pendingRemoval = pending

    let duration = undoDuration
    pendingRemovalTask = Task { @MainActor [weak self] in
      guard (try? await Task.sleep(for: duration)) != nil, !Task.isCancelled else { return }
      guard let self, self.pendingRemoval?.id == pending.id else { return }
      self.pendingRemoval = nil
      self.pendingRemovalTask = nil
      await self.commitRemoval(pending)
    }
  }

  /// Cancels the pending removal timer and restores the member to the list immediately.
  @MainActor
  func undoPendingRemoval() {
    guard let pending = pendingRemoval else { return }
    pendingRemovalTask?.cancel()
    pendingRemovalTask = nil
    pendingRemoval = nil
    restoreMember(pending)
  }

  /// Finalizes any pending removal immediately (for example when leaving the screen or removing another member).
  @MainActor
  func flushPendingRemoval() {
    guard let pending = pendingRemoval else { return }
    pendingRemovalTask?.cancel()
    pendingRemovalTask = nil
    pendingRemoval = nil
    Task { @MainActor [weak self] in
      await self?.commitRemoval(pending)
    }
  }

  /// Removes an account from the viewer's own list immediately, restoring it if the request fails.
  @MainActor
  func removeMember(_ member: AppBskyActorDefs.ProfileView) async {
    guard let index = members.firstIndex(where: { $0.did == member.did }) else { return }
    members.remove(at: index)

    let didString = member.did.didString()
    let knownItemURI = memberItemURIs.removeValue(forKey: didString)
    if let currentCount = listDetails?.listItemCount {
      listDetails = listDetails?.updatingListItemCount(max(0, currentCount - 1))
    }

    let pending = PendingMemberRemoval(
      member: member,
      index: index,
      listItemURI: knownItemURI
    )
    await commitRemoval(pending)
  }

  @MainActor
  private func commitRemoval(_ pending: PendingMemberRemoval) async {
    let didString = pending.member.did.didString()
    do {
      try await appState.listManager.removeMember(
        userDID: didString,
        from: listURI.description,
        listItemURI: pending.listItemURI
      )
    } catch {
      restoreMember(pending)
      logger.error("Failed to remove list member: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(for: error, action: "remove this person from the list")
        ?? String(localized: "Try again.", comment: "Generic retry prompt when a list action fails.")
      showingError = true
    }
  }

  @MainActor
  private func restoreMember(_ pending: PendingMemberRemoval) {
    let didString = pending.member.did.didString()
    if !members.contains(where: { $0.did == pending.member.did }) {
      members.insert(pending.member, at: min(pending.index, members.count))
    }
    if let knownItemURI = pending.listItemURI {
      memberItemURIs[didString] = knownItemURI
    }
    if let currentCount = listDetails?.listItemCount {
      listDetails = listDetails?.updatingListItemCount(currentCount + 1)
    }
  }

  // MARK: - Mod-list Block Actions

  /// Blocks every account currently on this moderation list.
  @MainActor
  func blockListAccounts() async {
    do {
      try await appState.blockList(listUri: listURI)
      await refreshData()
    } catch {
      logger.error("Failed to block list accounts: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(for: error, action: "block these accounts")
        ?? String(localized: "Try again.", comment: "Generic retry prompt when a list action fails.")
      showingError = true
    }
  }

  /// Removes the viewer's list-level block record for this moderation list.
  @MainActor
  func unblockListAccounts(listblockRecordUri: ATProtocolURI) async {
    do {
      try await appState.unblockList(listblockRecordUri: listblockRecordUri)
      await refreshData()
    } catch {
      logger.error("Failed to unblock list accounts: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(for: error, action: "unblock these accounts")
        ?? String(localized: "Try again.", comment: "Generic retry prompt when a list action fails.")
      showingError = true
    }
  }

  /// Mutes every account on this moderation list (private to the viewer).
  @MainActor
  func muteListAccounts() async {
    guard let client = appState.atProtoClient else { return }
    do {
      let code = try await client.app.bsky.graph.muteActorList(
        input: AppBskyGraphMuteActorList.Input(list: listURI)
      )
      guard (200..<300).contains(code) else {
        throw ListError.invalidResponse
      }
      NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)
      await refreshData()
    } catch {
      logger.error("Failed to mute list accounts: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(for: error, action: "mute these accounts")
        ?? String(localized: "Try again.", comment: "Generic retry prompt when a list action fails.")
      showingError = true
    }
  }

  /// Unmutes every account muted through this moderation list.
  @MainActor
  func unmuteListAccounts() async {
    guard let client = appState.atProtoClient else { return }
    do {
      let code = try await client.app.bsky.graph.unmuteActorList(
        input: AppBskyGraphUnmuteActorList.Input(list: listURI)
      )
      guard (200..<300).contains(code) else {
        throw ListError.invalidResponse
      }
      NotificationCenter.default.post(name: NSNotification.Name("UserGraphChanged"), object: nil)
      await refreshData()
    } catch {
      logger.error("Failed to unmute list accounts: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(for: error, action: "unmute these accounts")
        ?? String(localized: "Try again.", comment: "Generic retry prompt when a list action fails.")
      showingError = true
    }
  }

  /// Deletes the viewer's own list.
  @MainActor
  func deleteList() async -> Bool {
    do {
      try await appState.listManager.deleteList(listURI.description)
      return true
    } catch {
      logger.error("Failed to delete list: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(for: error, action: "delete this list")
        ?? String(localized: "Try again.", comment: "Generic retry prompt when a list action fails.")
      showingError = true
      return false
    }
  }
}

extension ListDetailViewModel {
  fileprivate func applyFirstMembersPage(_ page: ListManager.ListPage) {
    members = page.members
    memberItemURIs.removeAll()
    optedOutDIDs.removeAll()
    for item in page.items {
      memberItemURIs[item.subject.did.didString()] = item.uri
      if item.subjectOptedOut == true { optedOutDIDs.insert(item.subject.did) }
    }
    membersCursor = page.cursor
    hasMoreMembers = page.cursor != nil && !page.items.isEmpty
  }
}

struct ListDetailView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss
  @Environment(\.listsUseLocalNavigation) private var usesLocalNavigation
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var ownedModel: ListDetailViewModel?
  private let hostedMembers: ListDetailViewModel?
  private var model: ListDetailViewModel? { hostedMembers ?? ownedModel }
  @State private var didAttemptInit = false
  @State private var localDestination: ListLocalDestination?
  @State private var isConfirmingListMute = false
  @State private var isConfirmingListUnmute = false
  @State private var isConfirmingListBlock = false
  @State private var isConfirmingListUnblock = false
  @State private var isConfirmingListDelete = false
  @State private var isShowingReportSheet = false
  @State private var isPreparingEncryptedGroup = false
  @State private var encryptedGroupPrefill: EncryptedGroupPrefill?
  @State private var pendingOverflowPrefill: EncryptedGroupPrefill?
  @State private var starterPackSourceList: AppBskyGraphDefs.ListView?
  @Binding var path: CatbirdNavigationPath
  
  let listURIString: String
  
  init(listURIString: String, path: Binding<CatbirdNavigationPath>) {
    self.listURIString = listURIString
    self._path = path
    self.hostedMembers = nil
  }

  /// The navigation controller owns the tab picker, the active list and the Posts feed.
  init(membersOf model: ListDetailViewModel, path: Binding<CatbirdNavigationPath>) {
    listURIString = model.listURI.description
    _path = path
    hostedMembers = model
  }
  
  var body: some View {
    Group {
      if let viewModel = model {
        contentView(viewModel: viewModel)
      } else if !didAttemptInit {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        errorView
      }
    }
    .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
    .listLocalNavigationDestination($localDestination)
    .task {
      // Loads in tasks of their own, because covering the page ends this one and nothing would load the rest.
      if let hostedMembers {
        if hostedMembers.hasPostsFeed, !hostedMembers.isLoading, hostedMembers.members.isEmpty,
          hostedMembers.hasMoreMembers
        {
          Task { await hostedMembers.loadInitialMembers() }
        }
      } else if ownedModel == nil {
        let newModel = ListDetailViewModel(listURIString: listURIString, appState: appState)
        ownedModel = newModel
        didAttemptInit = true
        Task { await newModel?.loadInitialData() }
      }
    }
    .onAppear {
      // Pick up edits made on the Edit List screen.
      if let model {
        Task { await model.reloadDetailsFromCache() }
      }
    }
  }

  /// Opens a user profile in the tab's path, or hands off through `SceneNavigationContext` when hosted in Settings.
  private func openProfile(did: String) {
    if usesLocalNavigation {
      sceneContext.navigationManager.navigate(to: .profile(did))
    } else {
      path.append(NavigationDestination.profile(did))
    }
  }

  /// Pushes list screens with the tab's path, or locally when hosted in Settings.
  private func navigate(to destination: ListLocalDestination) {
    if usesLocalNavigation {
      localDestination = destination
      return
    }
    switch destination {
    case .detail(let uri):
      path.append(NavigationDestination.listFeed(uri))
    case .edit(let uri):
      path.append(NavigationDestination.editList(uri))
    case .members(let uri):
      path.append(NavigationDestination.listMembers(uri))
    }
  }
  
  @ViewBuilder
  private func tabPickerAndContent(viewModel: ListDetailViewModel) -> some View {
    @Bindable var viewModel = viewModel

    // Tab Picker
    Picker(selection: $viewModel.selectedTab) {
      ForEach(ListDetailTab.allCases, id: \.self) { tab in
        Text(tab.title).tag(tab)
      }
    } label: {
      Text("View", comment: "Accessibility label for segmented picker switching between a list's posts and people.")
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .padding(.horizontal, Space.screenMargin)
    .padding(.bottom, Space.sm)

    tabContent(viewModel: viewModel)
  }

  @ViewBuilder
  private func tabContent(viewModel: ListDetailViewModel) -> some View {
    #if os(iOS)
      @Bindable var viewModel = viewModel
      TabView(selection: $viewModel.selectedTab) {
        feedView(viewModel: viewModel)
          .tag(ListDetailTab.feed)

        membersView(viewModel: viewModel)
          .tag(ListDetailTab.members)
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
    #else
      Group {
        switch viewModel.selectedTab {
        case .feed:
          feedView(viewModel: viewModel)
        case .members:
          membersView(viewModel: viewModel)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    #endif
  }

  @ViewBuilder
  private func contentView(viewModel: ListDetailViewModel) -> some View {
    @Bindable var viewModel = viewModel
    
    VStack(spacing: 0) {
      // List header with details
      if let listDetails = viewModel.listDetails {
        listHeaderView(listDetails, viewModel: viewModel)
      } else if viewModel.isLoading {
        ProgressView()
          .padding()
      }
      
      if hostedMembers != nil
        || usesLocalNavigation
        || (viewModel.listDetails != nil && !viewModel.hasPostsFeed)
        || (viewModel.listDetails == nil && viewModel.errorMessage != nil)
      {
        membersView(viewModel: viewModel)
      } else {
        tabPickerAndContent(viewModel: viewModel)
      }
    }
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .overlay(alignment: .bottom) {
      if let pendingRemoval = viewModel.pendingRemoval {
        ListMemberRemovalUndoBanner(
          handle: pendingRemoval.member.handle.description,
          onUndo: {
            Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
              viewModel.undoPendingRemoval()
            }
          }
        )
        .padding(.horizontal, Space.screenMargin)
        .padding(.bottom, Space.lg)
        .catbirdTransition(.move(edge: .bottom).combined(with: .opacity))
        .id(pendingRemoval.id)
      }
    }
    .catbirdAnimation(MotionIntent.enter, value: viewModel.pendingRemoval?.id)
    .onChange(of: viewModel.pendingRemoval?.id) { _, _ in
      guard let pending = viewModel.pendingRemoval else { return }
      let announcement = String(
        localized: "Removed @\(pending.member.handle.description) from list. Undo available.",
        comment: "VoiceOver announcement after removing a member from a list when Undo is available."
      )
      AccessibilityNotification.Announcement(announcement).post()
    }
    .onDisappear {
      viewModel.flushPendingRemoval()
    }
    .onChange(of: viewModel.selectedTab) { _, newTab in
      if newTab == .members, viewModel.members.isEmpty, viewModel.hasMoreMembers {
        Task {
          await viewModel.loadInitialMembers()
        }
      }
    }
    .navigationTitle(
      viewModel.listDetails.map { Text(verbatim: $0.name) }
        ?? Text("List", comment: "Fallback navigation title for a user list.")
    )
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          listToolbarMenu(viewModel: viewModel)
        } label: {
          Image(systemName: "ellipsis")
            .accessibilityLabel("More Options")
        }
      }
    }
    .refreshable {
      await viewModel.refreshData()
    }
    .alert("Something Went Wrong", isPresented: $viewModel.showingError) {
      Button("OK") {
        viewModel.showingError = false
      }
    } message: {
      if let errorMessage = viewModel.errorMessage {
        Text(errorMessage)
      }
    }
    .alert("Mute accounts on this list", isPresented: $isConfirmingListMute) {
      Button("Cancel", role: .cancel) {}
      Button("Mute List", role: .destructive) {
        Task { await viewModel.muteListAccounts() }
      }
    } message: {
      Text("Posts from accounts on this list will be hidden from your feeds. Mutes are private.")
    }
    .alert("Unmute accounts on this list", isPresented: $isConfirmingListUnmute) {
      Button("Cancel", role: .cancel) {}
      Button("Unmute List") {
        Task { await viewModel.unmuteListAccounts() }
      }
    } message: {
      Text("Stop muting accounts on this list? Accounts you muted directly stay muted.")
    }
    .alert("Delete List", isPresented: $isConfirmingListDelete) {
      Button("Cancel", role: .cancel) {}
      Button("Delete List", role: .destructive) {
        Task {
          if await viewModel.deleteList() {
            dismiss()
          }
        }
      }
    } message: {
      let listName = viewModel.listDetails?.name ?? String(localized: "this list", comment: "Fallback list name in delete confirmation alert.")
      Text(
        "Delete “\(listName)”? This can’t be undone.",
        comment: "Confirmation alert message when deleting a user list — %1$@ is the list name."
      )
    }
    .alert("Block accounts on this list", isPresented: $isConfirmingListBlock) {
      Button("Cancel", role: .cancel) {}
      Button("Block accounts on this list", role: .destructive) {
        Task { await viewModel.blockListAccounts() }
      }
    } message: {
      Text("Accounts currently on this list will be blocked. Future membership changes may change which accounts are blocked. Accounts you blocked directly stay blocked.")
    }
    .alert("Stop blocking accounts on this list", isPresented: $isConfirmingListUnblock) {
      Button("Cancel", role: .cancel) {}
      Button("Stop blocking accounts on this list", role: .destructive) {
        if let blockedRecordUri = viewModel.listDetails?.viewer?.blocked {
          Task { await viewModel.unblockListAccounts(listblockRecordUri: blockedRecordUri) }
        }
      }
    } message: {
      Text("Stop blocking accounts on this list? Accounts you blocked directly stay blocked.")
    }
    .sheet(isPresented: $isShowingReportSheet) {
      reportSheet(viewModel: viewModel)
    }
    .sheet(item: Binding(
      get: { starterPackSourceList.map(StarterPackSource.init) },
      set: { if $0 == nil { starterPackSourceList = nil } }
    )) { source in
      StarterPackWizardView(mode: .createFromList(source.list)) { uri in
        path.append(NavigationDestination.starterPack(uri))
      }
      .applyAppStateEnvironment(appState)
    }
    .sheet(item: $encryptedGroupPrefill) { prefill in
      NewConversationView(initialGroupPrefill: prefill)
        .platformAgeProtected(.groupMessaging)
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
    }
    .alert(
      "Group Member Limit",
      isPresented: Binding(
        get: { pendingOverflowPrefill != nil },
        set: { if !$0 { pendingOverflowPrefill = nil } }
      )
    ) {
      Button("Cancel", role: .cancel) { pendingOverflowPrefill = nil }
      Button("Continue with 99 Members") {
        if let prefill = pendingOverflowPrefill {
          pendingOverflowPrefill = nil
          encryptedGroupPrefill = prefill
        }
      }
    } message: {
      if let overflow = pendingOverflowPrefill?.truncatedCount {
        let listName = viewModel.listDetails?.name ?? String(localized: "this list", comment: "Fallback list name in group member limit alert")
        Text(
          "Encrypted groups support up to 99 other members. The first 99 people from \(listName) will be selected (\(overflow) omitted).",
          comment: "Alert when starting an encrypted group from a Bluesky List with more than 99 members"
        )
      }
    }
  }

  @ViewBuilder
  private func listToolbarMenu(viewModel: ListDetailViewModel) -> some View {
    if viewModel.hasPostsFeed,
       !usesLocalNavigation,
       let listDetails = viewModel.listDetails,
       listDetails.purpose == .appbskygraphdefscuratelist,
       CopilotAvailability.isAvailable,
       !appState.userDID.isEmpty,
       appState.ageAccess.allows(.generalContent) {
      Button {
        let preview = AskCatbirdContextPreview(
          avatarURL: listDetails.avatar.flatMap { URL(string: $0.uriString()) },
          subtitle: "by @\(listDetails.creator.handle.description)",
          excerpt: listDetails.description,
          countLabel: listDetails.listItemCount.flatMap { count in
            count > 0 ? String(localized: "\(count) people", comment: "Member count in Ask Catbird curated list header.") : nil
          }
        )
        sceneContext.presentCopilot(
          context: .list(
            uri: viewModel.listURI.uriString(),
            name: listDetails.name,
            description: listDetails.description
          ),
          contextPreview: preview
        )
      } label: {
        Label("Ask Catbird", systemImage: "sparkles")
      }

      Divider()
    }

    if viewModel.isOwnList {
      Button {
        navigate(to: .edit(viewModel.listURI))
      } label: {
        Label("Edit List", systemImage: "pencil")
      }
      
      Button {
        navigate(to: .members(viewModel.listURI))
      } label: {
        Label("Manage Members", systemImage: "person.2.badge.gearshape")
      }

      if let listDetails = viewModel.listDetails,
         listDetails.purpose == .appbskygraphdefscuratelist,
         !usesLocalNavigation {
        Button {
          starterPackSourceList = listDetails
        } label: {
          Label {
            Text("Make Starter Pack", comment: "Menu action that creates a starter pack from the people on a list.")
          } icon: {
            Image(systemName: "person.3.sequence")
          }
        }
        .disabled((listDetails.listItemCount ?? 0) == 0)
      }
    }
    
    if let listDetails = viewModel.listDetails,
       listDetails.purpose.rawValue != "app.bsky.graph.defs#modlist" {
      Button {
        Task { await prepareEncryptedGroupFromList(viewModel: viewModel, listDetails: listDetails) }
      } label: {
        Label("Start Encrypted Group", systemImage: "lock.shield.fill")
      }
      .disabled(isPreparingEncryptedGroup)
    }

    if let listDetails = viewModel.listDetails, let shareURL = shareURL(for: listDetails) {
      ShareLink(item: shareURL) {
        Label("Share List", systemImage: "square.and.arrow.up")
      }
    }

    Button {
      Task { await viewModel.refreshData() }
    } label: {
      Label("Refresh", systemImage: "arrow.clockwise")
    }

    if viewModel.listDetails != nil, !viewModel.isOwnList {
      Divider()
      Button {
        isShowingReportSheet = true
      } label: {
        Label("Report List", systemImage: "flag")
      }
    }
    if let listDetails = viewModel.listDetails, listDetails.purpose == .appbskygraphdefsmodlist {
      Divider()

      if listDetails.viewer?.muted == true {
        Button {
          isConfirmingListUnmute = true
        } label: {
          Label("Unmute accounts on this list", systemImage: "speaker.wave.2")
        }
      } else {
        Button {
          isConfirmingListMute = true
        } label: {
          Label("Mute accounts on this list", systemImage: "speaker.slash")
        }
      }

      if listDetails.viewer?.blocked != nil {
        Button(role: .destructive) {
          isConfirmingListUnblock = true
        } label: {
          Label("Stop blocking accounts on this list", systemImage: "hand.raised.slash")
        }
      } else {
        Button(role: .destructive) {
          isConfirmingListBlock = true
        } label: {
          Label("Block accounts on this list", systemImage: "hand.raised")
        }
      }
    }

    if viewModel.isOwnList, viewModel.listDetails != nil {
      Divider()
      Button(role: .destructive) {
        isConfirmingListDelete = true
      } label: {
        Label("Delete List", systemImage: "trash")
      }
    }
  }

  private func shareURL(for listDetails: AppBskyGraphDefs.ListView) -> URL? {
    guard let rkey = listDetails.uri.recordKey else { return nil }
    let handle = listDetails.creator.handle.description
    return URL(string: "https://bsky.app/profile/\(handle)/lists/\(rkey)")
  }

  @ViewBuilder
  private func reportSheet(viewModel: ListDetailViewModel) -> some View {
    if let listDetails = viewModel.listDetails, let client = appState.atProtoClient {
      let reportingService = ReportingService(client: client)
      let subject = reportingService.createListSubject(uri: viewModel.listURI, cid: listDetails.cid)
      ReportFormView(
        reportingService: reportingService,
        subject: subject,
        contentDescription: String(
          localized: "List \"\(listDetails.name)\"",
          comment: "Target description in the report form when reporting a user list — %1$@ is the list name."
        )
      )
    }
  }
  
  private var errorView: some View {
    ContentUnavailableView(
      "List Not Found",
      systemImage: "exclamationmark.triangle",
      description: Text("This list couldn’t be found.")
    )
  }
  
  private func listHeaderView(_ listDetails: AppBskyGraphDefs.ListView, viewModel: ListDetailViewModel) -> some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .center, spacing: Space.md) {
        ListAvatarView(list: listDetails, size: AvatarSize.xl)
        
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(listDetails.name)
            .appFont(AppTextRole.title3.weight(.bold))
            .foregroundStyle(catbirdTheme.text(.primary))
            .lineLimit(2)

          Button {
            openProfile(did: listDetails.creator.did.didString())
          } label: {
            Text(creatorLine(for: listDetails))
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(catbirdTheme.accentText)
              .lineLimit(1)
          }
          .buttonStyle(.plain)
          .accessibilityHint(
            Text("Opens creator profile", comment: "Accessibility hint on list creator attribution button.")
          )

          HStack(spacing: Space.sm) {
            ListPurposeBadge(purpose: listDetails.purpose)

            if listDetails.viewer?.muted == true {
              CatbirdBadge("Muted", systemImage: "speaker.slash", tone: .warning)
            }
            if listDetails.viewer?.blocked != nil {
              CatbirdBadge("Blocked", systemImage: "hand.raised", tone: .danger)
            }

            Text(
              "\(listDetails.listItemCount ?? viewModel.members.count) members",
              comment: "Number of members on a user list — %1$lld is the member count."
            )
              .appFont(AppTextRole.caption)
              .foregroundStyle(catbirdTheme.text(.secondary))
          }
        }
        
        Spacer(minLength: 0)
      }

      if let description = listDetails.description?.trimmingCharacters(in: .whitespacesAndNewlines),
         !description.isEmpty {
        Text(description)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(4)
          .fixedSize(horizontal: false, vertical: true)
      }

      if listDetails.purpose == .appbskygraphdefscuratelist && !usesLocalNavigation {
        FeedLibraryButton(
          uri: listDetails.uri,
          displayName: listDetails.name,
          size: .regular,
          showsStatus: true,
          showsEducation: true
        )
      }

      if viewModel.isOwnList {
        ownerActions(viewModel: viewModel)
      } else if let target = ReferenceListOptOutTarget(
        viewer: appState.userDID, creator: listDetails.creator.did.didString(),
        list: listDetails.uri, purpose: listDetails.purpose,
        indexedRecord: listDetails.viewer?.referenceListOptOut
      ) {
        ReferenceListOptOutButton(target: target) {
          await viewModel.refreshData()
        }
        .id(target.list.uriString() + target.viewer)
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.top, Space.sm)
    .padding(.bottom, Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func ownerActions(viewModel: ListDetailViewModel) -> some View {
    HStack(spacing: 10) {
      Button {
        navigate(to: .edit(viewModel.listURI))
      } label: {
        Label {
          Text("Edit", comment: "Action button verb to edit a user list's name, description, or avatar.")
        } icon: {
          Image(systemName: "pencil")
        }
      }

      Button {
        navigate(to: .members(viewModel.listURI))
      } label: {
        Label("Add People", systemImage: "person.badge.plus")
      }
    }
    .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
  }

  /// The bird keeps an empty list company, but not a moderation list.
  @ViewBuilder
  private func emptyMembers(purpose: AppBskyGraphDefs.ListPurpose?) -> some View {
    if purpose == .appbskygraphdefsmodlist {
      ContentUnavailableView(
        "No Members",
        systemImage: "person.2.slash",
        description: Text("This list doesn’t have anyone on it yet.")
      )
    } else {
      CatbirdEmptyState("No Members", message: "This list doesn’t have anyone on it yet.")
    }
  }

  private func creatorLine(for listDetails: AppBskyGraphDefs.ListView) -> String {
    if listDetails.creator.did.didString() == appState.userDID {
      return String(localized: "List by you", comment: "Attribution shown on a list created by the signed-in user.")
    }
    return String(
      localized: "List by @\(listDetails.creator.handle.description)",
      comment: "Attribution shown on a list created by another user — %1$@ is the creator's handle (without @)."
    )
  }
  
  @ViewBuilder
  private func membersView(viewModel: ListDetailViewModel) -> some View {
    List {
      if viewModel.isWaitingForMembers {
        ProgressView()
          .frame(maxWidth: .infinity, minHeight: 120)
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
      } else if let error = viewModel.errorMessage, viewModel.members.isEmpty {
        ErrorStateView(
          message: error,
          title: String(
            localized: "Couldn’t Load Members", comment: "Error state title when list members fail to load."),
          style: .overlay,
          retryAction: { Task { await viewModel.loadInitialMembers() } }
        )
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
      } else if viewModel.members.isEmpty {
        emptyMembers(purpose: viewModel.listDetails?.purpose)
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
      } else {
        ForEach(viewModel.members, id: \.did) { member in
          ListMemberRowView(
            member: member,
            displayName: memberDisplayName(member),
            isOptedOut: model?.optedOutDIDs.contains(member.did) == true,
            isOwnList: viewModel.isOwnList,
            onOpenProfile: { openProfile(did: member.did.didString()) },
            onRemove: { removeMemberWithUndo(member, viewModel: viewModel) }
          )
          .listRowBackground(Color.clear)
          .listRowSeparator(member.did == viewModel.members.first?.did ? .hidden : .automatic, edges: .top)
          .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if viewModel.isOwnList {
              Button(role: .destructive) {
                removeMemberWithUndo(member, viewModel: viewModel)
              } label: {
                Label("Remove from List", systemImage: "person.badge.minus")
              }
            }
          }
        }
        if viewModel.hasMoreMembers {
          ProgressView()
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .task {
              await viewModel.loadMoreMembersIfNeeded()
            }
        }
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
  }

  private func removeMemberWithUndo(
    _ member: AppBskyActorDefs.ProfileView,
    viewModel: ListDetailViewModel
  ) {
    Motion.withAnimation(MotionIntent.exit, reduceMotion: reduceMotion) {
      viewModel.stageMemberRemoval(member)
    }
  }

  private func memberDisplayName(_ member: AppBskyActorDefs.ProfileView) -> String {
    if let displayName = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty {
      return displayName
    }
    return member.handle.description
  }
  
  @ViewBuilder
  private func feedView(viewModel: ListDetailViewModel) -> some View {
    FeedView(fetch: .list(viewModel.listURI), path: $path)
  }

  @MainActor
  private func prepareEncryptedGroupFromList(
    viewModel: ListDetailViewModel,
    listDetails: AppBskyGraphDefs.ListView
  ) async {
    guard !isPreparingEncryptedGroup else { return }
    isPreparingEncryptedGroup = true
    defer { isPreparingEncryptedGroup = false }

    do {
      var collected: [AppBskyActorDefs.ProfileView] = []
      var seenDIDs = Set<String>()
      var cursor: String?
      // Fetch up to 100 non-self members so we accurately detect >99 overflow.
      while collected.count <= MLSGroupSmartSplit.maxGroupParticipants {
        let page = try await appState.listManager.getListMembersPage(
          viewModel.listURI.description,
          cursor: cursor,
          limit: 50
        )
        for item in page.items where item.subjectOptedOut != true {
          let member = item.subject
          let did = member.did.didString()
          guard did != appState.userDID, seenDIDs.insert(did).inserted else { continue }
          collected.append(member)
        }
        guard let next = page.cursor, !page.items.isEmpty else { break }
        cursor = next
      }

      let participants = collected.map { member in
        MLSParticipantViewModel(
          id: member.did.didString(),
          handle: member.handle.description,
          displayName: member.displayName,
          avatarURL: member.finalAvatarURL()
        )
      }
      let knownTotal = max(participants.count, max(0, listDetails.listItemCount ?? participants.count))
      let prefill = EncryptedGroupPrefill(
        initialTitle: listDetails.name,
        participants: participants,
        knownTotalCount: knownTotal
      )
      if prefill.truncatedCount > 0 {
        pendingOverflowPrefill = prefill
      } else {
        encryptedGroupPrefill = prefill
      }
    } catch {
      Logger(subsystem: "blue.catbird", category: "ListDetailView")
        .error("Failed to prepare encrypted group from list: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "start a group chat from this list", comment: "Action phrase when loading list members to start an encrypted group chat fails")
      ) {
        viewModel.errorMessage = message
        viewModel.showingError = true
      }
    }
  }
}

#if DEBUG
#Preview("ListDetailView") {
    @Previewable @State var path = CatbirdNavigationPath()
  NavigationStack(path: $path) {
    ListDetailView(
      listURIString: "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.graph.list/example",
      path: $path
    )
  }
  .previewWithAuthenticatedState()
}
#endif

// MARK: - Member Row & Undo Banner

private struct ListMemberRowView: View {
  let member: AppBskyActorDefs.ProfileView
  let displayName: String
  let isOptedOut: Bool
  let isOwnList: Bool
  let onOpenProfile: () -> Void
  let onRemove: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  #endif
  @State private var isHovered = false
  @State private var isRemoveHovered = false

  private var showsTrailingRemoveButton: Bool {
    guard isOwnList else { return false }
    #if os(macOS)
      return true
    #else
      return horizontalSizeClass == .regular || isHovered
    #endif
  }

  var body: some View {
    HStack(alignment: .center, spacing: Space.sm) {
      Button(action: onOpenProfile) {
        memberIdentity
      }
      .buttonStyle(.plain)
      .accessibilityHint(Text("Opens profile", comment: "Accessibility hint on a list member row."))

      if showsTrailingRemoveButton {
        Button(action: onRemove) {
          Image(systemName: "minus.circle")
            .appFont(AppTextRole.body)
            .foregroundStyle(isRemoveHovered ? catbirdTheme.semantic(.danger) : catbirdTheme.text(.secondary))
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isRemoveHovered = $0 }
        .help(Text("Remove from List", comment: "Tooltip for trailing button that removes a member from a list."))
        .accessibilityLabel(
          Text(
            "Remove \(displayName) from list",
            comment: """
              Accessibility label for trailing button that removes a member from a list \
              — %1$@ is the member's name or handle.
              """
          )
        )
      }

      Image(systemName: "chevron.forward")
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.tertiary))
        .accessibilityHidden(true)
    }
    .padding(.vertical, Space.xs)
    .onHover { isHovered = $0 }
    .modifier(
      ListMemberRowActionsModifier(
        isOwnList: isOwnList,
        onOpenProfile: onOpenProfile,
        onRemove: onRemove
      )
    )
  }

  private var memberIdentity: some View {
    HStack(alignment: .center, spacing: Space.md) {
      AsyncProfileImage(
        url: member.finalAvatarURL(),
        displayName: member.displayName,
        handle: member.handle.description,
        size: ControlHeight.minHitTarget,
        did: member.did.didString(),
        labels: member.labels
      )
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(displayName)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)

        Text(verbatim: "@\(member.handle.description)")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(1)

        if isOptedOut {
          CatbirdBadge("Opted Out", systemImage: "person.crop.circle.badge.minus", tone: .warning)
        }

        if let bio = member.description?.trimmingCharacters(in: .whitespacesAndNewlines), !bio.isEmpty {
          Text(bio)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.primary))
            .lineLimit(2)
            .padding(.top, Space.hairline)
        }
      }

      Spacer(minLength: 0)
    }
    .contentShape(Rectangle())
  }
}

private struct ListMemberRowActionsModifier: ViewModifier {
  let isOwnList: Bool
  let onOpenProfile: () -> Void
  let onRemove: () -> Void

  func body(content: Content) -> some View {
    if isOwnList {
      content
        .contextMenu {
          Button(action: onOpenProfile) {
            Label("View Profile", systemImage: "person")
          }
          Divider()
          Button(role: .destructive, action: onRemove) {
            Label("Remove from List", systemImage: "person.badge.minus")
          }
        }
        .accessibilityAction(
          named: Text(
            "Remove from List",
            comment: "Accessibility action on a list member row to remove them from the list."
          )
        ) {
          onRemove()
        }
    } else {
      content
    }
  }
}

private struct ListMemberRemovalUndoBanner: View {
  let handle: String
  let onUndo: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    HStack(spacing: Space.lg) {
      Text(
        "Removed @\(handle) from list",
        comment: "Banner message shown after removing a member from a list — %1$@ is the member's handle."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(catbirdTheme.text(.primary))
      .lineLimit(2)
      .multilineTextAlignment(.leading)

      Button(action: onUndo) {
        Text("Undo", comment: "Action button to undo removing a member from a list.")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.accentText)
          .frame(minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.xs)
    .catbirdGlass(.regular, in: Radius.md.shape, interactive: true)
    .catbirdElevation(.floating)
    .accessibilityElement(children: .contain)
  }
}

// MARK: - Starter Pack Source

/// Identifies the list a new starter pack is seeded from, for sheet presentation.
private struct StarterPackSource: Identifiable {
  let list: AppBskyGraphDefs.ListView
  var id: String { list.uri.uriString() }
}
