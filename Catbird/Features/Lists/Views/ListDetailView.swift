import SwiftUI
import Petrel
import OSLog
import NukeUI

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
  // MARK: - Properties
  
  private let appState: AppState
  let listURI: ATProtocolURI
  private let logger = Logger(subsystem: "blue.catbird", category: "ListDetailView")
  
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
  
  // MARK: - Initialization
  
  init?(listURIString: String, appState: AppState) {
    guard let uri = try? ATProtocolURI(uriString: listURIString) else {
      return nil
    }
    self.listURI = uri
    self.appState = appState
  }
  
  // MARK: - Data Loading
  
  @MainActor
  func loadInitialData() async {
    guard !isLoading else { return }
    
    isLoading = true
    errorMessage = nil
    
    do {
      listDetails = try await appState.listManager.getListDetails(listURI.description)
      
      if !hasPostsFeed || selectedTab == .members {
        await loadInitialMembers()
      }
      
      logger.info("Loaded list data: \(self.listDetails?.name ?? "unknown")")
    } catch {
      logger.error("Failed to load list data: \(error.localizedDescription)")
      errorMessage = error.localizedDescription
      showingError = true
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
      let page = try await appState.listManager.getListMembersPage(listURI.description, cursor: nil, limit: 50)
      members = page.members
      memberItemURIs.removeAll()
      for item in page.items {
        memberItemURIs[item.subject.did.didString()] = item.uri
      }
      membersCursor = page.cursor
      hasMoreMembers = page.cursor != nil && !page.items.isEmpty
    } catch {
      logger.error("Failed to load initial members: \(error.localizedDescription)")
      errorMessage = error.localizedDescription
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
        listURI.description,
        cursor: membersCursor,
        limit: 50
      )
      let existingDIDs = Set(members.map(\.did))
      let newMembers = page.members.filter { !existingDIDs.contains($0.did) }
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
    do {
      listDetails = try await appState.listManager.getListDetails(listURI.description, forceRefresh: true)
      if !hasPostsFeed || selectedTab == .members || !members.isEmpty {
        await loadInitialMembers()
      }
      logger.info("Refreshed list data")
    } catch {
      logger.error("Failed to refresh list data: \(error.localizedDescription)")
      errorMessage = error.localizedDescription
      showingError = true
    }
  }
  // MARK: - Member Actions

  /// Removes an account from the viewer's own list, restoring it if the request fails.
  @MainActor
  func removeMember(_ member: AppBskyActorDefs.ProfileView) async {
    guard let index = members.firstIndex(where: { $0.did == member.did }) else { return }
    withAnimation { _ = members.remove(at: index) }
    
    let didString = member.did.didString()
    let knownItemURI = memberItemURIs[didString]
    memberItemURIs.removeValue(forKey: didString)
    
    if let currentCount = listDetails?.listItemCount {
      listDetails = listDetails?.updatingListItemCount(max(0, currentCount - 1))
    }

    do {
      try await appState.listManager.removeMember(
        userDID: didString,
        from: listURI.description,
        listItemURI: knownItemURI
      )
    } catch {
      withAnimation { members.insert(member, at: min(index, members.count)) }
      if let knownItemURI {
        memberItemURIs[didString] = knownItemURI
      }
      if let currentCount = listDetails?.listItemCount {
        listDetails = listDetails?.updatingListItemCount(currentCount + 1)
      }
      logger.error("Failed to remove list member: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(for: error, action: "remove this person from the list")
        ?? String(localized: "Try again.", comment: "Generic retry prompt when a list action fails.")
      showingError = true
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
}

struct ListDetailView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.dismiss) private var dismiss
  @Environment(\.listsUseLocalNavigation) private var usesLocalNavigation
  @State private var vm: ListDetailViewModel?
  @State private var didAttemptInit = false
  @State private var localDestination: ListLocalDestination?
  @State private var feedSelectedTab: Int = 0
  @State private var isConfirmingListBlock = false
  @State private var isConfirmingListUnblock = false
  @State private var isShowingReportSheet = false
  @State private var isPreparingEncryptedGroup = false
  @State private var encryptedGroupPrefill: EncryptedGroupPrefill?
  @State private var pendingOverflowPrefill: EncryptedGroupPrefill?
  @State private var starterPackSourceList: AppBskyGraphDefs.ListView?
  @Binding var path: NavigationPath
  
  let listURIString: String
  
  init(listURIString: String, path: Binding<NavigationPath>) {
    self.listURIString = listURIString
    self._path = path
  }
  
  var body: some View {
    Group {
      if let viewModel = vm {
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
      if vm == nil {
        let listDetailViewModel = ListDetailViewModel(listURIString: listURIString, appState: appState)
        vm = listDetailViewModel
        didAttemptInit = true
        await listDetailViewModel?.loadInitialData()
      }
    }
    .onAppear {
      // Pick up edits made on the Edit List screen.
      if let vm {
        Task { await vm.reloadDetailsFromCache() }
      }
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
    .padding(.horizontal, 16)
    .padding(.bottom, 8)

    // Tab Content
    TabView(selection: $viewModel.selectedTab) {
      feedView(viewModel: viewModel)
        .tag(ListDetailTab.feed)

      membersView(viewModel: viewModel)
        .tag(ListDetailTab.members)
    }
    #if os(iOS)
    .tabViewStyle(.page(indexDisplayMode: .never))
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
      
      if usesLocalNavigation || (viewModel.listDetails != nil && !viewModel.hasPostsFeed) {
        // Settings manages the list here, and moderation lists have no feed, so show people only.
        membersView(viewModel: viewModel)
      } else {
        tabPickerAndContent(viewModel: viewModel)
      }
    }
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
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
    if let listDetails = viewModel.listDetails, listDetails.purpose.rawValue == "app.bsky.graph.defs#modlist" {
      Divider()

      if listDetails.viewer?.blocked != nil {
        Button("Stop blocking accounts on this list", role: .destructive) {
          isConfirmingListUnblock = true
        }
      } else {
        Button("Block accounts on this list", role: .destructive) {
          isConfirmingListBlock = true
        }
      }
    }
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
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center, spacing: 14) {
        ListAvatarView(list: listDetails, size: 64)
        
        VStack(alignment: .leading, spacing: 4) {
          Text(listDetails.name)
            .appFont(AppTextRole.title3)
            .fontWeight(.bold)
            .foregroundStyle(.primary)
            .lineLimit(2)

          Button {
            path.append(NavigationDestination.profile(listDetails.creator.did.didString()))
          } label: {
            Text(creatorLine(for: listDetails))
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .buttonStyle(.plain)
          // Profiles open in the main app, not inside Settings.
          .allowsHitTesting(!usesLocalNavigation)

          HStack(spacing: 8) {
            ListPurposeBadge(purpose: listDetails.purpose)

            Text(
              "\(listDetails.listItemCount ?? viewModel.members.count) members",
              comment: "Number of members on a user list — %1$lld is the member count."
            )
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
          }
        }
        
        Spacer(minLength: 0)
      }

      if let description = listDetails.description?.trimmingCharacters(in: .whitespacesAndNewlines),
         !description.isEmpty {
        Text(description)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.primary)
          .lineLimit(4)
          .fixedSize(horizontal: false, vertical: true)
      }

      if viewModel.isOwnList {
        ownerActions(viewModel: viewModel)
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, 8)
    .padding(.bottom, 12)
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
      if (viewModel.isLoading || viewModel.isLoadingMoreMembers) && viewModel.members.isEmpty {
        ProgressView()
          .frame(maxWidth: .infinity, minHeight: 120)
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
      } else if let error = viewModel.errorMessage, viewModel.members.isEmpty {
        ContentUnavailableView(
          "Could Not Load Members",
          systemImage: "exclamationmark.triangle",
          description: Text(error)
        )
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
      } else if viewModel.members.isEmpty {
        ContentUnavailableView(
          "No Members",
          systemImage: "person.2.slash",
          description: Text("This list doesn’t have anyone on it yet.")
        )
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
      } else {
        ForEach(viewModel.members, id: \.did) { member in
          Button {
            path.append(NavigationDestination.profile(member.did.didString()))
          } label: {
            HStack(alignment: .top, spacing: 12) {
              AsyncProfileImage(url: member.finalAvatarURL(), size: 44, did: member.did.didString(), labels: member.labels)
                .accessibilityHidden(true)
              
              VStack(alignment: .leading, spacing: 2) {
                Text(memberDisplayName(member))
                  .appFont(AppTextRole.subheadline)
                  .fontWeight(.semibold)
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                
                Text(verbatim: "@\(member.handle.description)")
                  .appFont(AppTextRole.footnote)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)

                if let bio = member.description?.trimmingCharacters(in: .whitespacesAndNewlines), !bio.isEmpty {
                  Text(bio)
                    .appFont(AppTextRole.footnote)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .padding(.top, 2)
                }
              }
              
              Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .listRowBackground(Color.clear)
          .listRowSeparator(member.did == viewModel.members.first?.did ? .hidden : .automatic, edges: .top)
          .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if viewModel.isOwnList {
              Button(role: .destructive) {
                Task { await viewModel.removeMember(member) }
              } label: {
                Label("Remove from List", systemImage: "person.badge.minus")
              }
            }
          }
          // Profiles open in the main app, not inside Settings.
          .allowsHitTesting(!usesLocalNavigation)
          .accessibilityRemoveTraits(usesLocalNavigation ? .isButton : [])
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

  private func memberDisplayName(_ member: AppBskyActorDefs.ProfileView) -> String {
    if let displayName = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty {
      return displayName
    }
    return member.handle.description
  }
  
  @ViewBuilder
  private func feedView(viewModel: ListDetailViewModel) -> some View {
    FeedView(
      fetch: .list(viewModel.listURI),
      path: $path,
      selectedTab: $feedSelectedTab
    )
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
        for member in page.members {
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
      viewModel.errorMessage = error.localizedDescription
      viewModel.showingError = true
    }
  }
}

#Preview("ListDetailView") {
  @Previewable @State var path = NavigationPath()
  NavigationStack(path: $path) {
    ListDetailView(
      listURIString: "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.graph.list/example",
      path: $path
    )
  }
  .previewWithAuthenticatedState()
}

// MARK: - Starter Pack Source

/// Identifies the list a new starter pack is seeded from, for sheet presentation.
private struct StarterPackSource: Identifiable {
  let list: AppBskyGraphDefs.ListView
  var id: String { list.uri.uriString() }
}
