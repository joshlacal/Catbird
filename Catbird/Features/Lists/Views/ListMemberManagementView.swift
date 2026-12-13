import SwiftUI
import Petrel
import OSLog
import NukeUI

@MainActor
@Observable
final class ListMemberManagementViewModel {
  // MARK: - Properties
  
  private let appState: AppState
  private let listURI: String
  private let logger = Logger(subsystem: "blue.catbird", category: "ListMemberManagement")
  
  // Core data
  var listDetails: AppBskyGraphDefs.ListView?
  var members: [AppBskyActorDefs.ProfileView] = []
  var searchResults: [AppBskyActorDefs.ProfileView] = []
  private var memberItemURIs: [String: ATProtocolURI] = [:]
  
  // State
  var isLoading = false
  var isLoadingMoreMembers = false
  var hasMoreMembers = true
  private var membersCursor: String?
  var isSearching = false
  var searchText = ""
  var errorMessage: String?
  var showingError = false
  // Operations tracking
  private var operationsInProgress: Set<String> = []
  
  // Search debounce
  private var searchTask: Task<Void, Never>?
  
  // MARK: - Computed Properties
  
  var canAddMembers: Bool {
    guard let listDetails = listDetails else { return false }
    // Only allow adding members to own lists or lists with appropriate permissions
    let currentUserDID = appState.userDID
    return listDetails.creator.did.didString() == currentUserDID
  }
  
  var filteredSearchResults: [AppBskyActorDefs.ProfileView] {
    // Filter out users who are already members
    let memberDIDs = Set(members.map { $0.did.didString() })
    return searchResults.filter { !memberDIDs.contains($0.did.didString()) }
  }
  
  // MARK: - Initialization
  
  init(listURI: String, appState: AppState) {
    self.listURI = listURI
    self.appState = appState
    logger.info("ListMemberManagementViewModel initialized with URI: \(listURI)")
  }
  
  // MARK: - Data Loading
  
  @MainActor
  func loadData() async {
    guard !isLoading else { return }
    
    logger.info("Starting to load data for list: \(self.listURI)")
    
    isLoading = true
    errorMessage = nil
    
    do {
      // Wait for client to be available (with timeout)
      var attempts = 0
      let maxAttempts = 50 // 5 seconds max wait
      while appState.atProtoClient == nil && attempts < maxAttempts {
        logger.debug("Waiting for ATProto client to initialize (attempt \(attempts + 1)/\(maxAttempts))")
        try await Task.sleep(nanoseconds: 100_000_000) // 100ms
        attempts += 1
      }
      
      // Final validation that we have a client
      guard appState.atProtoClient != nil else {
        logger.error("ATProto client not available after waiting")
        throw ListError.clientNotInitialized
      }
      
      logger.debug("ATProto client available, proceeding with data load")
      
      // Load list details and members concurrently
      async let listDetailsTask = appState.listManager.getListDetails(listURI)
      async let membersPageTask = appState.listManager.getListMembersPage(listURI, cursor: nil, limit: 50)
      
      listDetails = try await listDetailsTask
      let page = try await membersPageTask
      members = page.members
      memberItemURIs.removeAll()
      for item in page.items {
        memberItemURIs[item.subject.did.didString()] = item.uri
      }
      membersCursor = page.cursor
      hasMoreMembers = page.cursor != nil && !page.items.isEmpty
      
      logger.info("Successfully loaded list data: \(self.members.count) members for list '\(self.listDetails?.name ?? "Unknown")'")
      
    } catch {
      logger.error("Failed to load list data: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "load list members", comment: "Action phrase when loading list member management data fails")
      ) {
        errorMessage = message
        showingError = true
      }
    }
    
    isLoading = false
  }
  
  @MainActor
  func loadMoreMembersIfNeeded() async {
    guard !isLoadingMoreMembers, hasMoreMembers, !isLoading else { return }
    isLoadingMoreMembers = true
    defer { isLoadingMoreMembers = false }
    
    do {
      let page = try await appState.listManager.getListMembersPage(
        listURI,
        cursor: membersCursor,
        limit: 50
      )
      let existingDIDs = Set(members.map { $0.did.didString() })
      let newMembers = page.members.filter { !existingDIDs.contains($0.did.didString()) }
      members.append(contentsOf: newMembers)
      for item in page.items {
        memberItemURIs[item.subject.did.didString()] = item.uri
      }
      membersCursor = page.cursor
      hasMoreMembers = page.cursor != nil && !page.items.isEmpty
    } catch {
      logger.error("Failed to load more members: \(error.localizedDescription)")
    }
  }
  
  @MainActor
  func refreshData() async {
    do {
      // Force refresh from server
      listDetails = try await appState.listManager.getListDetails(listURI, forceRefresh: true)
      membersCursor = nil
      hasMoreMembers = true
      let page = try await appState.listManager.getListMembersPage(listURI, cursor: nil, limit: 50)
      members = page.members
      memberItemURIs.removeAll()
      for item in page.items {
        memberItemURIs[item.subject.did.didString()] = item.uri
      }
      membersCursor = page.cursor
      hasMoreMembers = page.cursor != nil && !page.items.isEmpty
      
      logger.info("Refreshed list data: \(self.members.count) members")
      
    } catch {
      logger.error("Failed to refresh list data: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "refresh list members", comment: "Action phrase when refreshing list members fails")
      ) {
        errorMessage = message
        showingError = true
      }
    }
  }
  
  // MARK: - Search
  
  func searchUsers() {
    // Cancel previous search
    searchTask?.cancel()
    
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    
    // Clear results if query is empty
    guard !query.isEmpty else {
      searchResults = []
      return
    }
    
    // Debounce search
    searchTask = Task { @MainActor in
      // Wait for debounce period
      try? await Task.sleep(nanoseconds: 300_000_000) // 300ms
      
      guard !Task.isCancelled else { return }
      
      await performSearch(query: query)
    }
  }
  
  @MainActor
  private func performSearch(query: String) async {
    guard let client = appState.atProtoClient else { return }
    
    isSearching = true
    
    do {
      let (responseCode, searchData) = try await client.app.bsky.actor.searchActors(
        input: .init(
          term: query,
          limit: 20,
          cursor: nil
        )
      )
      
      guard responseCode == 200, let searchData = searchData else {
        logger.warning("Search returned invalid response")
        return
      }
      
      searchResults = searchData.actors as [AppBskyActorDefs.ProfileView]
      logger.debug("Search found \(searchData.actors.count) users for query: \(query)")
      
    } catch {
      logger.error("Search failed: \(error.localizedDescription)")
    }
    
    isSearching = false
  }
  
  // MARK: - Member Management
  
  @MainActor
  func addMember(_ userDID: String) async {
    guard !operationsInProgress.contains(userDID) else { return }
    
    operationsInProgress.insert(userDID)
    defer { operationsInProgress.remove(userDID) }
    
    let candidate = searchResults.first(where: { $0.did.didString() == userDID })
    
    do {
      // Search results are filtered against loaded member pages only. With more
      // pages unloaded, ask the server so a second listitem is never created.
      if hasMoreMembers, !members.contains(where: { $0.did.didString() == userDID }),
         let existingURI = try await appState.listManager.existingListItemURI(of: userDID, in: listURI) {
        memberItemURIs[userDID] = existingURI
        searchResults.removeAll { $0.did.didString() == userDID }
        logger.info("Skipped adding \(userDID): already a member")
        return
      }
      let createdURI = try await appState.listManager.addMember(userDID: userDID, to: listURI, skipDuplicateCheck: true)
      
      // Apply add locally
      if let createdURI {
        memberItemURIs[userDID] = createdURI
      }
      if let candidate, !members.contains(where: { $0.did.didString() == userDID }) {
        withAnimation {
          members.insert(candidate, at: 0)
        }
      }
      if let count = listDetails?.listItemCount {
        listDetails = listDetails?.updatingListItemCount(count + 1)
      }
      
      // Remove from search results
      searchResults.removeAll { $0.did.didString() == userDID }
      
      logger.info("Successfully added member: \(userDID)")
      
    } catch {
      logger.error("Failed to add member: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "add this person to the list", comment: "Action phrase when adding a member to a list fails")
      ) {
        errorMessage = message
        showingError = true
      }
    }
  }
  
  @MainActor
  func removeMember(_ userDID: String) async {
    guard !operationsInProgress.contains(userDID) else { return }
    
    operationsInProgress.insert(userDID)
    defer { operationsInProgress.remove(userDID) }
    
    let itemURI = memberItemURIs[userDID]
    let removedIndex = members.firstIndex(where: { $0.did.didString() == userDID })
    let removedMember = removedIndex.map { members[$0] }
    
    // Apply remove locally
    if let removedIndex {
      withAnimation {
        _ = members.remove(at: removedIndex)
      }
    }
    memberItemURIs.removeValue(forKey: userDID)
    if let count = listDetails?.listItemCount {
      listDetails = listDetails?.updatingListItemCount(max(0, count - 1))
    }
    
    do {
      try await appState.listManager.removeMember(userDID: userDID, from: listURI, listItemURI: itemURI)
      logger.info("Successfully removed member: \(userDID)")
      
    } catch {
      // Rollback on failure
      if let removedMember, let removedIndex {
        withAnimation {
          members.insert(removedMember, at: min(removedIndex, members.count))
        }
      }
      if let itemURI {
        memberItemURIs[userDID] = itemURI
      }
      if let count = listDetails?.listItemCount {
        listDetails = listDetails?.updatingListItemCount(count + 1)
      }
      logger.error("Failed to remove member: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "remove this person from the list", comment: "Action phrase when removing a member from a list fails")
      ) {
        errorMessage = message
        showingError = true
      }
    }
  }
  
  func isOperationInProgress(for userDID: String) -> Bool {
    operationsInProgress.contains(userDID)
  }
}

struct ListMemberManagementView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.listsUseLocalNavigation) private var usesLocalNavigation
  @State private var viewModel: ListMemberManagementViewModel?
  @State private var showingMemberOptions = false
  @State private var selectedMember: AppBskyActorDefs.ProfileView?
  @State private var initializationFailed = false
  @State private var errorMessage: String?
  
  let listURI: String
  
  init(listURI: String) {
    self.listURI = listURI
    logger.debug("🔵 ListMemberManagementView init with URI: \(listURI)")
  }
  
  var body: some View {
    // Always pushed onto an existing stack, so it doesn't wrap itself in a NavigationStack.
    Group {
      if initializationFailed {
        errorView
      } else if let viewModel = viewModel {
        contentView(viewModel: viewModel)
      } else {
        loadingView
      }
    }
    .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle("Manage Members")
    .modifier(ManageMembersTitleDisplayModifier())
    .task {
      guard viewModel == nil else { return }
      await initializeView()
    }
  }
  
  @ViewBuilder
  private func contentView(viewModel: ListMemberManagementViewModel) -> some View {
    Group {
      if viewModel.isLoading && viewModel.members.isEmpty {
        loadingView
      } else {
        membersListView
      }
    }
    .modifier(MemberSearchModifier(viewModel: viewModel))
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        if !viewModel.members.isEmpty {
          Menu {
            Button("Refresh") {
              Task {
                await viewModel.refreshData()
              }
            }
          } label: {
            Image(systemName: "ellipsis.circle")
              .accessibilityLabel("More Options")
          }
        }
      }
    }
    .alert("Something Went Wrong", isPresented: Binding(
      get: { viewModel.showingError },
      set: { _ in viewModel.showingError = false }
    )) {
      Button("OK") {
        viewModel.showingError = false
      }
    } message: {
      if let errorMessage = viewModel.errorMessage {
        Text(errorMessage)
      }
    }
    .refreshable {
      await viewModel.refreshData()
    }
  }
  
  private var errorView: some View {
    ContentUnavailableStateView(
      title: String(localized: "Couldn’t Load Members"),
      description: errorMessage,
      systemImage: "exclamationmark.triangle",
      iconTint: .red,
      showsBackground: false,
      actionTitle: String(localized: "Try Again"),
      action: {
        Task { @MainActor in
          await initializeView()
        }
      }
    )
  }
  
  @MainActor
  private func initializeView() async {
    logger.debug("🔵 ListMemberManagementView initializeView started")
    logger.debug("🔵 Input listURI: '\(listURI)'")
    logger.debug("🔵 appState.isAuthenticated: \(appState.isAuthenticated)")
    logger.debug("🔵 appState.atProtoClient != nil: \(appState.atProtoClient != nil)")
    
    // Reset state
    initializationFailed = false
    errorMessage = nil
    
    do {
      // Validate URI format
      logger.debug("🔵 Validating URI format...")
      guard !listURI.isEmpty && listURI.contains("at://") else {
        logger.debug("🔴 URI validation failed: empty=\(!listURI.isEmpty), contains-at=\(listURI.contains("at://"))")
        throw InitializationError.invalidURI(listURI)
      }
      logger.debug("🔵 URI validation passed")
      
      // Check authentication
      logger.debug("🔵 Checking authentication...")
      guard appState.isAuthenticated else {
        logger.debug("🔴 Authentication check failed")
        throw InitializationError.notAuthenticated
      }
      logger.debug("🔵 Authentication check passed")
      
      // Wait for client to be available (with reasonable timeout)
      logger.debug("🔵 Waiting for ATProto client...")
      var attempts = 0
      let maxAttempts = 30 // 3 seconds max wait
      while appState.atProtoClient == nil && attempts < maxAttempts {
        logger.debug("🔵 Waiting for ATProto client (attempt \(attempts + 1)/\(maxAttempts))")
        try await Task.sleep(nanoseconds: 100_000_000) // 100ms
        attempts += 1
      }
      
      guard appState.atProtoClient != nil else {
        logger.debug("🔴 ATProto client not available after waiting")
        throw InitializationError.clientNotAvailable
      }
      logger.debug("🔵 ATProto client is available")
      
      // Create viewModel with consistent AppState
      logger.debug("🔵 Creating viewModel with consistent AppState")
      viewModel = ListMemberManagementViewModel(listURI: listURI, appState: appState)
      
      // Load data
      logger.debug("🔵 Loading initial data")
      await viewModel?.loadData()
      
      logger.debug("🔵 ListMemberManagementView initialization successful")
      
    } catch {
      logger.error("ListMemberManagementView initialization failed: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "load list members", comment: "Action phrase when initializing list member management fails")
      ) {
        initializationFailed = true
        errorMessage = message
      }
    }
  }
  
  // MARK: - Members List
  
  @ViewBuilder
  private var membersListView: some View {
    if let viewModel = viewModel {
      List {
        if viewModel.canAddMembers && !viewModel.filteredSearchResults.isEmpty {
          Section("Add People") {
            ForEach(viewModel.filteredSearchResults, id: \.did) { user in
              SearchResultRow(
                user: user,
                isAddingInProgress: viewModel.isOperationInProgress(for: user.did.didString())
              ) {
                Task {
                  await viewModel.addMember(user.did.didString())
                }
              }
            }
          }
        }

        if viewModel.members.isEmpty {
          emptyStateView
        } else {
          Section {
            ForEach(viewModel.members, id: \.did) { member in
              MemberRow(
                member: member,
                canRemove: viewModel.canAddMembers,
                isRemovingInProgress: viewModel.isOperationInProgress(for: member.did.didString()),
                onRemove: {
                  Task {
                    await viewModel.removeMember(member.did.didString())
                  }
                },
                // Profiles open in the main app, not inside Settings.
                onTap: usesLocalNavigation ? nil : {
                  sceneContext.navigationManager.navigate(to: .profile(member.did.didString()), in: nil)
                }
              )
            }
            if viewModel.hasMoreMembers {
              ProgressView()
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .task {
                  await viewModel.loadMoreMembersIfNeeded()
                }
            }
          } header: {
            Text(
              "\(viewModel.listDetails?.listItemCount ?? viewModel.members.count) members",
              comment: "Section header showing number of members on a user list — %1$lld is the member count."
            )
          }
        }
      }
#if os(iOS)
      .listStyle(.insetGrouped)
#elseif os(macOS)
      .listStyle(.inset)
#endif
    }
  }
  
  private var emptyStateView: some View {
    VStack(spacing: 16) {
      Image(systemName: "person.2")
        .appFont(size: 48)
        .foregroundStyle(.secondary)
      
      Text("No Members Yet")
        .appFont(AppTextRole.headline)
      
      Group {
        if viewModel?.canAddMembers == true {
          Text("Search for people above to add them to this list.")
        } else {
          Text("This list doesn’t have anyone on it yet.")
        }
      }
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
  }
  
  private var loadingView: some View {
    VStack(spacing: 16) {
      ProgressView()
        .scaleEffect(1.5)
      
      Text("Loading…")
        .appFont(AppTextRole.headline)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: - Supporting Views

struct SearchResultRow: View {
  let user: AppBskyActorDefs.ProfileView
  let isAddingInProgress: Bool
  let onAdd: () -> Void
  
  var body: some View {
    HStack(spacing: 12) {
      // Avatar
        LazyImage(url: user.finalAvatarURL()) { state in
        if let image = state.image {
          image
            .resizable()
            .scaledToFill()
        } else {
          Circle()
            .fill(.secondary.opacity(0.3))
        }
      }
      .frame(width: 40, height: 40)
      .clipShape(Circle())
      
      // Profile Info
      VStack(alignment: .leading, spacing: 2) {
        Text(user.displayName ?? user.handle.description)
          .appFont(AppTextRole.subheadline)
          .fontWeight(.medium)
          .lineLimit(1)
        
        Text(verbatim: "@\(user.handle)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      
      Spacer()
      
      // Add Button
      Button(action: onAdd) {
        HStack(spacing: 4) {
          Image(systemName: "plus")
          Text("Add")
        }
      }
      .buttonStyle(.catbird(.tonal, size: .sm, isLoading: isAddingInProgress))
    }
  }
}

struct MemberRow: View {
  let member: AppBskyActorDefs.ProfileView
  let canRemove: Bool
  let isRemovingInProgress: Bool
  let onRemove: () -> Void
  let onTap: (() -> Void)?
  
  var body: some View {
    HStack(spacing: 12) {
      // Avatar
      LazyImage(url: member.finalAvatarURL()) { state in
        if let image = state.image {
          image
            .resizable()
            .scaledToFill()
        } else {
          Circle()
            .fill(.secondary.opacity(0.3))
        }
      }
      .frame(width: 44, height: 44)
      .clipShape(Circle())
      
      // Profile Info
      VStack(alignment: .leading, spacing: 2) {
        Text(member.displayName ?? member.handle.description)
          .appFont(AppTextRole.subheadline)
          .fontWeight(.medium)
          .lineLimit(1)
        
        Text(verbatim: "@\(member.handle)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        
        if let description = member.description, !description.isEmpty {
          Text(description)
            .appFont(AppTextRole.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .padding(.top, 1)
        }
      }
      
      Spacer()
      
      // Remove Button
      if canRemove {
        CatbirdIconButton(
          systemImage: "minus",
          label: Text(
            "Remove \(member.displayName ?? member.handle.description)",
            comment: "Accessibility label for button to remove a member from a list — %1$@ is the member's name or handle."
          ),
          kind: .destructive,
          size: .sm,
          isLoading: isRemovingInProgress,
          action: onRemove
        )
      }
    }
    .contentShape(Rectangle())
    .onTapGesture {
      onTap?()
    }
  }
}

// MARK: - Modifiers

private struct ManageMembersTitleDisplayModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

/// Adds the "search people to add" field for list owners.
private struct MemberSearchModifier: ViewModifier {
  let viewModel: ListMemberManagementViewModel

  func body(content: Content) -> some View {
    if viewModel.canAddMembers {
      content
        .searchable(
          text: Binding(
            get: { viewModel.searchText },
            set: { newValue in
              viewModel.searchText = newValue
              viewModel.searchUsers()
            }
          ),
          prompt: "Search people to add"
        )
        .onSubmit(of: .search) {
          viewModel.searchUsers()
        }
    } else {
      content
    }
  }
}

enum InitializationError: LocalizedError {
  case invalidURI(String)
  case notAuthenticated
  case clientNotAvailable
  
  var errorDescription: String? {
    switch self {
    case .invalidURI:
      return String(localized: "This list couldn’t be found.", comment: "Error message when a list URI is invalid or cannot be found.")
    case .notAuthenticated:
      return String(localized: "Sign in to manage this list.", comment: "Error message when attempting to manage list members while signed out.")
    case .clientNotAvailable:
      return String(localized: "Couldn’t connect. Try again.", comment: "Error message when the network client fails to become ready for list management.")
    }
  }
}

#if DEBUG
#Preview("ListMemberManagementView") {
  NavigationStack {
    ListMemberManagementView(listURI: "at://did:plc:example/app.bsky.graph.list/example")
  }
  .previewWithAuthenticatedState()
}
#endif
