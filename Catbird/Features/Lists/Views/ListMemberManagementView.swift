import SwiftUI
import Petrel
import OSLog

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
  private var memberItemURIs: [String: ATProtocolURI] = [:]
  
  // State
  var isLoading = false
  var isLoadingMoreMembers = false
  var hasMoreMembers = true
  private var membersCursor: String?
  var errorMessage: String?
  var showingError = false
  /// Why the members did not load, while none show. "No Members Yet" would be a guess.
  private(set) var loadErrorMessage: String?
  // Operations tracking
  private var operationsInProgress: Set<String> = []
  
  // MARK: - Computed Properties

  /// Whether someone is on the list, as far as its loaded pages and the changes made here tell.
  func isMember(_ userDID: String) -> Bool {
    memberItemURIs[userDID] != nil || members.contains { $0.did.didString() == userDID }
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
    loadErrorMessage = nil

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
      reportLoadFailure(
        error,
        action: String(
          localized: "load list members", comment: "Action phrase when loading list member management data fails"))
    }

    isLoading = false
  }

  /// An alert when members already show, otherwise an error in their place.
  private func reportLoadFailure(_ error: Error, action: String) {
    guard let reason = ListError.loadFailureReason(error) else { return }
    if members.isEmpty {
      loadErrorMessage = reason
    } else {
      errorMessage = UserFacingError.message(for: error, action: action)
      showingError = true
    }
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
      
      loadErrorMessage = nil
      logger.info("Refreshed list data: \(self.members.count) members")
      
    } catch {
      logger.error("Failed to refresh list data: \(error.localizedDescription)")
      reportLoadFailure(
        error,
        action: String(localized: "refresh list members", comment: "Action phrase when refreshing list members fails"))
    }
  }
  
  // MARK: - Member Management

  /// Adds someone the search found, or takes them off the list again.
  func toggleMember(_ person: AppBskyActorDefs.ProfileView) async {
    if isMember(person.did.didString()) {
      await removeMember(person.did.didString())
    } else {
      await addMember(person)
    }
  }

  private func addMember(_ person: AppBskyActorDefs.ProfileView) async {
    let userDID = person.did.didString()
    guard !operationsInProgress.contains(userDID) else { return }

    operationsInProgress.insert(userDID)
    defer { operationsInProgress.remove(userDID) }

    do {
      // Only the loaded pages are known here. With more to load, ask the server, so that nobody
      // gets onto the list twice.
      if hasMoreMembers,
        let existingURI = try await appState.listManager.existingListItemURI(of: userDID, in: listURI)
      {
        memberItemURIs[userDID] = existingURI
        logger.info("Skipped adding \(userDID): already a member")
        return
      }
      let createdURI = try await appState.listManager.addMember(
        userDID: userDID, to: listURI, skipDuplicateCheck: true)

      memberItemURIs[userDID] = createdURI
      // A page loaded meanwhile may have brought them along, and on a list that did not load, one
      // person would look like everyone on it.
      if loadErrorMessage == nil, !members.contains(where: { $0.did.didString() == userDID }) {
        members.insert(person, at: 0)
      }
      if let count = listDetails?.listItemCount {
        listDetails = listDetails?.updatingListItemCount(count + 1)
      }
      logger.info("Successfully added member: \(userDID)")

    } catch {
      logger.error("Failed to add member: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(
          localized: "add this person to the list", comment: "Action phrase when adding a member to a list fails")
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
  @State private var searchText = ""
  @State private var search = PickerSearch<AppBskyActorDefs.ProfileView>()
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
        errorView(message: errorMessage ?? "")
      } else if let viewModel = viewModel {
        contentView(viewModel: viewModel)
      } else {
        loadingView
      }
    }
    .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle("Manage Members")
    .modifier(ManageMembersTitleDisplayModifier())
    .modifier(MemberSearchModifier(isOffered: isOwnList, text: $searchText))
    .onChange(of: searchText) {
      search.update(searchText) { try await findPeople(matching: $0) }
    }
    .task {
      guard viewModel == nil else { return }
      // Loads in a task of its own, because covering the page ends this one and nothing would load the rest.
      Task { await initializeView() }
    }
  }
  
  /// A list lives in its creator's account, so its address says who can change it before it loads.
  /// The search field has to know that early: iOS hides one that arrives later until the list is
  /// pulled down.
  private var isOwnList: Bool {
    listURI.hasPrefix("at://\(appState.userDID)/")
  }

  private func findPeople(matching query: String) async throws -> [AppBskyActorDefs.ProfileView] {
    guard let client = appState.atProtoClient else { throw Petrel.NetworkError.authenticationRequired }
    let (code, response) = try await client.app.bsky.actor.searchActors(input: .init(q: query, limit: 20))
    guard code == 200, let response else { throw Petrel.NetworkError.responseError(statusCode: code) }
    return response.actors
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
  
  private func errorView(message: String) -> some View {
    ErrorStateView(
      message: message,
      title: String(localized: "Couldn’t Load Members", comment: "Error state title when list members fail to load."),
      style: .overlay,
      retryAction: {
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
      
    } catch let error as InitializationError {
      logger.error("ListMemberManagementView initialization failed: \(error.localizedDescription)")
      initializationFailed = true
      errorMessage = error.errorDescription
    } catch {
      logger.debug("Left the member screen before it was ready")
    }
  }
}

// MARK: - Members List

extension ListMemberManagementView {
  @ViewBuilder
  private var membersListView: some View {
    if let viewModel = viewModel {
      List {
        if !search.isIdle {
          PickerSearchResults(search: search, id: \.did) { person in
            row(for: person) {
              PickerToggleButton(
                name: person.pickerName,
                isIncluded: viewModel.isMember(person.did.didString()),
                isLoading: viewModel.isOperationInProgress(for: person.did.didString())
              ) {
                Task { await viewModel.toggleMember(person) }
              }
            }
          }
        } else if viewModel.members.isEmpty {
          emptyMembers(viewModel: viewModel)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else {
          membersSection(viewModel: viewModel)
        }
      }
#if os(iOS)
      .listStyle(.insetGrouped)
#elseif os(macOS)
      .listStyle(.inset)
#endif
    }
  }

  private func membersSection(viewModel: ListMemberManagementViewModel) -> some View {
    Section {
      ForEach(viewModel.members, id: \.did) { member in
        row(for: member) {
          if isOwnList {
            removeButton(for: member, viewModel: viewModel)
          }
        }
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

  private func row(
    for person: AppBskyActorDefs.ProfileView, @ViewBuilder control: () -> some View
  ) -> some View {
    PersonPickerRow(
      person: person,
      about: person.description,
      // Profiles open in the main app, not inside Settings.
      onOpen: usesLocalNavigation
        ? nil
        : { sceneContext.navigationManager.navigate(to: .profile(person.did.didString()), in: nil) },
      control: control
    )
  }

  private func removeButton(
    for member: AppBskyActorDefs.ProfileView, viewModel: ListMemberManagementViewModel
  ) -> some View {
    let did = member.did.didString()
    return CatbirdIconButton(
      systemImage: "minus",
      label: Text(
        "Remove \(member.pickerName)",
        comment: """
          Accessibility label for button to remove a member from a list — %1$@ is the member's name or handle.
          """
      ),
      kind: .destructive,
      size: .sm,
      isLoading: viewModel.isOperationInProgress(for: did),
      action: { Task { await viewModel.removeMember(did) } }
    )
  }

  /// The bird keeps an empty list company, but not a moderation list or a failed load.
  @ViewBuilder
  private func emptyMembers(viewModel: ListMemberManagementViewModel) -> some View {
    let message: LocalizedStringResource =
      isOwnList
      ? "Search for people above to add them to this list."
      : "This list doesn’t have anyone on it yet."
    if let loadErrorMessage = viewModel.loadErrorMessage {
      errorView(message: loadErrorMessage)
    } else if viewModel.listDetails?.purpose == .appbskygraphdefsmodlist {
      ContentUnavailableView("No Members Yet", systemImage: "person.2", description: Text(message))
    } else {
      CatbirdEmptyState("No Members Yet", message: message)
    }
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

/// Adds the "search people to add" field for list owners. It stays in view, because adding people
/// is what they come here for.
private struct MemberSearchModifier: ViewModifier {
  let isOffered: Bool
  @Binding var text: String

  func body(content: Content) -> some View {
    if isOffered {
      content
        .searchable(text: $text, placement: placement, prompt: "Search people to add")
        .autocorrectionDisabled()
    } else {
      content
    }
  }

  private var placement: SearchFieldPlacement {
    #if os(iOS)
      .navigationBarDrawer(displayMode: .always)
    #else
      .automatic
    #endif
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
