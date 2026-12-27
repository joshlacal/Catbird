import SwiftUI
import Petrel
import OSLog
import NukeUI

@MainActor
@Observable
final class ListsManagerViewModel {
  // MARK: - Properties
  
  private let appState: AppState
  private let logger = Logger(subsystem: "blue.catbird", category: "ListsManagerView")
  
  // Data
  var userLists: [AppBskyGraphDefs.ListView] = [] {
    didSet { updateProjections() }
  }
  /// The account's own starter packs. Only loaded when the screen isn't filtered by purpose.
  var starterPacks: [AppBskyGraphDefs.StarterPackViewBasic] = [] {
    didSet { updateProjections() }
  }
  // State
  var isLoading = false
  var isRefreshing = false
  var errorMessage: String?
  var showingError = false
  /// What failed to load. Only shown when there is nothing else to show, in place of the empty
  /// screen, which would claim there are no lists.
  var loadFailure: LoadFailure? { listsFailure ?? starterPacksFailure }
  /// Kept apart and until the next success, because either can load while the other doesn't.
  private var listsFailure: LoadFailure?
  private var starterPacksFailure: LoadFailure?
  /// False until the lists arrived once, so a screen left while loading starts over on return.
  private(set) var hasLoaded = false
  var showingCreateList = false
  var showingCreateStarterPack = false
  var showingDeleteConfirmation = false
  var listToDelete: AppBskyGraphDefs.ListView?
  var starterPackToEdit: EditableStarterPack?
  var starterPackToDelete: AppBskyGraphDefs.StarterPackViewBasic?
  var showingDeleteStarterPackConfirmation = false
  var isLoadingStarterPackAction = false

  struct LoadFailure: Equatable {
    let title: String
    let message: String
  }

  struct EditableStarterPack: Identifiable {
    var id: String { pack.uri.uriString() }
    let pack: AppBskyGraphDefs.StarterPackView
  }
  
  // Search and filtering
  var searchText = "" {
    didSet { updateProjections() }
  }
  /// When set, only lists with this purpose are shown.
  let purposeFilter: AppBskyGraphDefs.ListPurpose?
  
  // MARK: - Precomputed Projections
  
  struct ListSection: Identifiable {
    let id: String
    let category: String
    let lists: [AppBskyGraphDefs.ListView]
  }
  
  private(set) var hasLists: Bool = false
  private(set) var sections: [ListSection] = []
  private(set) var filteredStarterPacks: [AppBskyGraphDefs.StarterPackViewBasic] = []

  var showsStarterPacks: Bool { purposeFilter == nil }

  /// True when there are no lists or starter packs to show, before search filtering.
  var isEmpty: Bool { !hasLists && starterPacks.isEmpty }

  /// True when a search matched nothing.
  var hasNoSearchResults: Bool { sections.isEmpty && filteredStarterPacks.isEmpty }
  
  var filteredLists: [AppBskyGraphDefs.ListView] {
    sections.flatMap(\.lists)
  }
  
  var sortedCategories: [String] {
    sections.map(\.category)
  }
  
  var groupedLists: [String: [AppBskyGraphDefs.ListView]] {
    Dictionary(uniqueKeysWithValues: sections.map { ($0.category, $0.lists) })
  }
  
  private func updateProjections() {
    let manageable = userLists.filter { list in
      guard list.purpose != .appbskygraphdefsreferencelist else { return false }
      guard let purposeFilter else { return true }
      return list.purpose == purposeFilter
    }
    hasLists = !manageable.isEmpty
    
    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    let searchLower = trimmed.lowercased()
    
    var peopleLists: [AppBskyGraphDefs.ListView] = []
    var modLists: [AppBskyGraphDefs.ListView] = []
    var otherLists: [AppBskyGraphDefs.ListView] = []
    
    for list in manageable {
      if !searchLower.isEmpty {
        let nameMatch = list.name.localizedCaseInsensitiveContains(searchLower)
        let descMatch = list.description?.localizedCaseInsensitiveContains(searchLower) ?? false
        if !nameMatch && !descMatch {
          continue
        }
      }
      switch list.purpose {
      case .appbskygraphdefscuratelist:
        peopleLists.append(list)
      case .appbskygraphdefsmodlist:
        modLists.append(list)
      default:
        otherLists.append(list)
      }
    }
    
    var result: [ListSection] = []
    if !peopleLists.isEmpty {
      result.append(ListSection(
        id: "people",
        category: String(localized: "People Lists", comment: "Section header for curated people lists."),
        lists: peopleLists
      ))
    }
    if !modLists.isEmpty {
      result.append(ListSection(
        id: "mod",
        category: String(localized: "Moderation Lists", comment: "Section header for moderation lists used to mute or block accounts."),
        lists: modLists
      ))
    }
    if !otherLists.isEmpty {
      result.append(ListSection(
        id: "other",
        category: String(localized: "Other Lists", comment: "Section header for miscellaneous user lists."),
        lists: otherLists
      ))
    }
    sections = result

    filteredStarterPacks = starterPacks.filter { pack in
      guard !searchLower.isEmpty else { return true }
      guard let record = pack.record.decoded(AppBskyGraphStarterpack.self) else { return false }
      return record.name.localizedCaseInsensitiveContains(searchLower)
        || (record.description?.localizedCaseInsensitiveContains(searchLower) ?? false)
    }
  }
  
  // MARK: - Initialization
  
  init(appState: AppState, purposeFilter: AppBskyGraphDefs.ListPurpose? = nil) {
    self.appState = appState
    self.purposeFilter = purposeFilter
    updateProjections()
  }
  
  // MARK: - Data Loading
  
  @MainActor
  func loadData() async {
    guard !isLoading else { return }
    
    isLoading = true
    errorMessage = nil

    do {
      async let packs: Void = loadStarterPacks()
      userLists = try await appState.listManager.loadUserLists()
      listsFailure = nil
      logger.info("Loaded \(self.userLists.count) user lists")
      await packs
      hasLoaded = true
    } catch {
      logger.error("Failed to load user lists: \(error.localizedDescription)")
      reportLoadFailure(
        error, action: String(localized: "load your lists", comment: "Action phrase when loading user lists fails"))
    }
    
    isLoading = false
  }
  
  @MainActor
  func refreshData() async {
    guard !isRefreshing else { return }
    
    isRefreshing = true

    do {
      async let packs: Void = loadStarterPacks()
      userLists = try await appState.listManager.loadUserLists(forceRefresh: true)
      listsFailure = nil
      logger.info("Refreshed \(self.userLists.count) user lists")
      await packs
      hasLoaded = true
    } catch {
      logger.error("Failed to refresh user lists: \(error.localizedDescription)")
      reportLoadFailure(
        error,
        action: String(localized: "refresh your lists", comment: "Action phrase when refreshing user lists fails"))
    }

    isRefreshing = false
  }

  /// An alert when lists or starter packs already show, otherwise an error in their place.
  private func reportLoadFailure(_ error: Error, action: String) {
    guard let reason = ListError.loadFailureReason(error) else { return }
    if !hasLists {
      listsFailure = LoadFailure(title: String(localized: "Couldn’t Load Lists"), message: reason)
    }
    if !isEmpty {
      errorMessage = UserFacingError.message(for: error, action: action)
      showingError = true
    }
  }
  
  /// Loads the account's starter packs. A failure leaves the section as it was; lists still load,
  /// and only an otherwise empty screen says so.
  @MainActor
  func loadStarterPacks() async {
    guard showsStarterPacks, let client = appState.atProtoClient else { return }
    do {
      let params = AppBskyGraphGetActorStarterPacks.Parameters(
        actor: try ATIdentifier(string: appState.userDID),
        limit: 100,
        cursor: nil
      )
      let (responseCode, output) = try await client.app.bsky.graph.getActorStarterPacks(input: params)
      guard responseCode == 200, let packs = output?.starterPacks else {
        throw ListError.invalidResponse
      }
      starterPacks = packs
      starterPacksFailure = nil
    } catch {
      logger.error("Failed to load starter packs: \(error.localizedDescription)")
      guard let reason = ListError.loadFailureReason(error) else { return }
      starterPacksFailure = LoadFailure(title: String(localized: "Couldn’t Load Starter Packs"), message: reason)
    }
  }

  /// Picks up lists created from this screen, which `ListManager` adds to its cache.
  @MainActor
  func syncFromCache() {
    userLists = appState.listManager.userLists
  }

  // MARK: - List Management
  
  @MainActor
  func deleteList(_ list: AppBskyGraphDefs.ListView) async {
    do {
      try await appState.listManager.deleteList(list.uri.description)
      
      // Remove from local array
      userLists.removeAll { $0.uri.description == list.uri.description }
      
      logger.info("Successfully deleted list: \(list.name)")
      
    } catch {
      logger.error("Failed to delete list: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "delete this list", comment: "Action phrase when deleting a list fails")
      ) {
        errorMessage = message
        showingError = true
      }
    }
  }
  
  func confirmDelete(_ list: AppBskyGraphDefs.ListView) {
    listToDelete = list
    showingDeleteConfirmation = true
  }

  func confirmDeleteStarterPack(_ pack: AppBskyGraphDefs.StarterPackViewBasic) {
    starterPackToDelete = pack
    showingDeleteStarterPackConfirmation = true
  }

  @MainActor
  func beginEditingStarterPack(_ basic: AppBskyGraphDefs.StarterPackViewBasic) async {
    guard !isLoadingStarterPackAction, let client = appState.atProtoClient else { return }
    isLoadingStarterPackAction = true
    defer { isLoadingStarterPackAction = false }
    do {
      let params = AppBskyGraphGetStarterPack.Parameters(starterPack: basic.uri)
      let (code, output) = try await client.app.bsky.graph.getStarterPack(input: params)
      guard (200..<300).contains(code), let fullPack = output?.starterPack else {
        throw ListError.invalidResponse
      }
      starterPackToEdit = EditableStarterPack(pack: fullPack)
    } catch {
      logger.error("Failed to load starter pack for edit: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "load this starter pack", comment: "Action phrase when loading a starter pack for editing fails")
      ) {
        errorMessage = message
        showingError = true
      }
    }
  }

  @MainActor
  func deleteStarterPack(_ basic: AppBskyGraphDefs.StarterPackViewBasic) async {
    guard !isLoadingStarterPackAction, let client = appState.atProtoClient else { return }
    isLoadingStarterPackAction = true
    defer { isLoadingStarterPackAction = false }
    do {
      let params = AppBskyGraphGetStarterPack.Parameters(starterPack: basic.uri)
      let (code, output) = try await client.app.bsky.graph.getStarterPack(input: params)
      guard (200..<300).contains(code), let fullPack = output?.starterPack else {
        throw ListError.invalidResponse
      }
      try await StarterPackService.shared.deleteStarterPack(
        client: client,
        starterPack: fullPack,
        accountDID: appState.userDID
      )
      starterPacks.removeAll { $0.uri == basic.uri }
      logger.info("Successfully deleted starter pack: \(basic.uri.uriString())")
    } catch {
      logger.error("Failed to delete starter pack: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "delete this starter pack", comment: "Action phrase when deleting a starter pack fails")
      ) {
        errorMessage = message
        showingError = true
      }
    }
  }
}

struct ListsManagerView: View {
  @Environment(AppState.self) private var appState
  @State private var viewModel: ListsManagerViewModel?

  /// True when shown inside Settings › Moderation. The Settings sheet has its own navigation
  /// stack, so rows push there instead of onto the tab behind the sheet, and only moderation
  /// lists are shown to match the Settings row.
  private let isHostedInSettings: Bool
  private let path: Binding<CatbirdNavigationPath>?

  init(isHostedInSettings: Bool = false, path: Binding<CatbirdNavigationPath>? = nil) {
    self.isHostedInSettings = isHostedInSettings
    self.path = path
  }

  var body: some View {
    Group {
      if let viewModel {
        ListsManagerContent(viewModel: viewModel, isHostedInSettings: isHostedInSettings, path: path)
      } else {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle(
      isHostedInSettings
        ? Text("Moderation Lists", comment: "Navigation title for the moderation lists manager inside Settings.")
        : Text("My Lists", comment: "Navigation title for the user's lists manager.")
    )
    .modifier(ListsManagerTitleDisplayModifier(isInline: isHostedInSettings))
    .environment(\.listsUseLocalNavigation, isHostedInSettings)
    .task {
      let model =
        viewModel
        ?? ListsManagerViewModel(
          appState: appState,
          purposeFilter: isHostedInSettings ? .appbskygraphdefsmodlist : nil
        )
      viewModel = model
      guard !model.hasLoaded else { return }
      await model.loadData()
    }
  }
}

// MARK: - Content

/// The loaded screen. Takes a non-optional view model so its bindings and modifiers stay simple.
private struct ListsManagerContent: SettingsFormContent {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Bindable var viewModel: ListsManagerViewModel
  let isHostedInSettings: Bool
  let path: Binding<CatbirdNavigationPath>?
  @State private var localDestination: ListLocalDestination?

  var body: some View {
    content
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          if viewModel.showsStarterPacks {
            Menu {
              Button {
                viewModel.showingCreateList = true
              } label: {
                Label {
                  Text("New List", comment: "Menu action to create a new list.")
                } icon: {
                  Image(systemName: "list.bullet")
                }
              }
              Button {
                viewModel.showingCreateStarterPack = true
              } label: {
                Label {
                  Text("New Starter Pack", comment: "Menu action to create a new starter pack.")
                } icon: {
                  Image(systemName: "person.3.sequence")
                }
              }
            } label: {
              Image(systemName: "plus")
            }
            .accessibilityLabel(Text("Create", comment: "Accessibility label for the menu that creates a list or starter pack."))
          } else {
            Button {
              viewModel.showingCreateList = true
            } label: {
              Image(systemName: "plus")
            }
            .accessibilityLabel(Text("New Moderation List", comment: "Accessibility label for the button that creates a moderation list."))
          }
        }
      }
      .listLocalNavigationDestination($localDestination)
      .refreshable {
        await viewModel.refreshData()
      }
      .searchable(text: $viewModel.searchText, prompt: "Search your lists")
      .modifier(
        ListsManagerPresentations(
          viewModel: viewModel,
          isHostedInSettings: isHostedInSettings,
          onOpenList: { uri in navigate(to: .detail(uri)) },
          onOpenStarterPack: { uri in push(.starterPack(uri)) }
        )
      )
  }

  @ViewBuilder
  private var content: some View {
    if viewModel.isLoading && viewModel.userLists.isEmpty {
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if viewModel.isEmpty, let failure = viewModel.loadFailure {
      ErrorStateView(
        message: failure.message,
        title: failure.title,
        style: .overlay,
        retryAction: { Task { await viewModel.loadData() } }
      )
    } else if viewModel.isEmpty {
      emptyStateView
    } else if viewModel.hasNoSearchResults {
      ContentUnavailableView.search(text: viewModel.searchText)
    } else {
      listsView
    }
  }

  @ViewBuilder
  private var emptyStateView: some View {
    if isHostedInSettings {
      ContentUnavailableView {
        Label("No Moderation Lists Yet", systemImage: "list.bullet.rectangle")
      } description: {
        Text("Create a moderation list to mute or block a group of accounts at once.")
      } actions: {
        Button("Create List") {
          viewModel.showingCreateList = true
        }
        .buttonStyle(.catbird(.primary, size: .md))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      CatbirdEmptyState(
        "Start a List",
        message: "Group accounts into a public list you can browse or pin, or put together a starter pack.",
        mood: .neutral
      ) {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Space.sm) {
            emptyListActions
          }
          VStack(spacing: Space.sm) {
            emptyListActions
          }
        }
      }
    }
  }

  @ViewBuilder
  private var emptyListActions: some View {
    Button("Create List") {
      viewModel.showingCreateList = true
    }
    .buttonStyle(.catbird(.primary, size: .md))
    if viewModel.showsStarterPacks {
      Button {
        viewModel.showingCreateStarterPack = true
      } label: {
        Text("New Starter Pack", comment: "Button to create a new starter pack from the empty lists screen.")
      }
      .buttonStyle(.catbird(.tonal, size: .md))
    }
  }

  private var listsView: some View {
    List {
      ForEach(viewModel.sections) { section in
        Section(section.category) {
          ForEach(section.lists, id: \.uri) { list in
            ListManagerRow(
              list: list,
              onNavigate: { navigate(to: $0) },
              onDelete: { viewModel.confirmDelete(list) }
            )
          }
        }
      }

      if !viewModel.filteredStarterPacks.isEmpty {
        Section {
          ForEach(viewModel.filteredStarterPacks, id: \.uri) { pack in
            Button {
              push(.starterPack(pack.uri))
            } label: {
              StarterPackRowView(pack: pack, hasMargins: false)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
              Button(role: .destructive) {
                viewModel.confirmDeleteStarterPack(pack)
              } label: {
                Label("Delete Starter Pack", systemImage: "trash")
              }

              Button {
                Task { await viewModel.beginEditingStarterPack(pack) }
              } label: {
                Label("Edit Starter Pack", systemImage: "pencil")
              }
              .tint(.accentColor)
            }
            .contextMenu {
              Button {
                Task { await viewModel.beginEditingStarterPack(pack) }
              } label: {
                Label("Edit Starter Pack", systemImage: "pencil")
              }

              Divider()

              Button(role: .destructive) {
                viewModel.confirmDeleteStarterPack(pack)
              } label: {
                Label("Delete Starter Pack", systemImage: "trash")
              }
            }
          }
        } header: {
          Text("Starter Packs", comment: "Section header for the user's own starter packs on the lists screen.")
        }
      }
    }
    .modifier(ListsManagerListStyleModifier())
  }

  private func navigate(to destination: ListLocalDestination) {
    if isHostedInSettings {
      localDestination = destination
      return
    }
    switch destination {
    case .detail(let uri):
      push(.listFeed(uri))
    case .edit(let uri):
      push(.editList(uri))
    case .members(let uri):
      push(.listMembers(uri))
    }
  }

  private func push(_ destination: NavigationDestination) {
    if let path {
      path.wrappedValue.append(destination)
    } else {
      sceneContext.navigationManager.navigate(to: destination)
    }
  }
}

// MARK: - Presentations

/// Error and delete alerts plus the create-list sheet.
private struct ListsManagerPresentations: ViewModifier {
  @Bindable var viewModel: ListsManagerViewModel
  let isHostedInSettings: Bool
  let onOpenList: (ATProtocolURI) -> Void
  let onOpenStarterPack: (ATProtocolURI) -> Void

  func body(content: Content) -> some View {
    content
      .alert("Something Went Wrong", isPresented: $viewModel.showingError) {
        Button("OK") {
          viewModel.showingError = false
        }
      } message: {
        if let errorMessage = viewModel.errorMessage {
          Text(errorMessage)
        }
      }
      .alert("Delete List", isPresented: $viewModel.showingDeleteConfirmation, presenting: viewModel.listToDelete) { list in
        Button("Cancel", role: .cancel) {
          viewModel.listToDelete = nil
        }
        Button("Delete", role: .destructive) {
          viewModel.listToDelete = nil
          Task { await viewModel.deleteList(list) }
        }
      } message: { list in
        Text(
          "Delete “\(list.name)”? This can’t be undone.",
          comment: "Confirmation alert message when deleting a user list — %1$@ is the list name."
        )
      }
      .alert(
        "Delete Starter Pack",
        isPresented: $viewModel.showingDeleteStarterPackConfirmation,
        presenting: viewModel.starterPackToDelete
      ) { pack in
        Button("Cancel", role: .cancel) {
          viewModel.starterPackToDelete = nil
        }
        Button("Delete", role: .destructive) {
          viewModel.starterPackToDelete = nil
          Task { await viewModel.deleteStarterPack(pack) }
        }
      } message: { pack in
        let name: String = {
          if let record = pack.record.decoded(AppBskyGraphStarterpack.self) {
            return record.name
          }
          return String(localized: "this starter pack", comment: "Fallback starter pack name in delete alert.")
        }()
        Text(
          "Delete “\(name)”? This can’t be undone.",
          comment: "Confirmation alert message when deleting a starter pack — %1$@ is the starter pack name."
        )
      }
      .sheet(isPresented: $viewModel.showingCreateList, onDismiss: {
        viewModel.syncFromCache()
      }) {
        CreateListView(
          initialPurpose: isHostedInSettings ? .appbskygraphdefsmodlist : .appbskygraphdefscuratelist,
          isPresentedAsSheet: true
        ) { created in
          viewModel.syncFromCache()
          onOpenList(created.uri)
        }
      }
      .sheet(isPresented: $viewModel.showingCreateStarterPack) {
        StarterPackWizardView(mode: .create) { uri in
          onOpenStarterPack(uri)
          Task { await viewModel.loadStarterPacks() }
        }
      }
      .sheet(item: $viewModel.starterPackToEdit) { editable in
        StarterPackWizardView(mode: .edit(existingPack: editable.pack)) { _ in
          Task { await viewModel.loadStarterPacks() }
        }
      }
  }
}

private struct ListsManagerListStyleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content
      .listStyle(.insetGrouped)
      .scrollContentBackground(.hidden)
    #else
    content
      .listStyle(.inset)
    #endif
  }
}

// MARK: - Supporting Views

struct ListManagerRow: View {
  @Environment(AppState.self) private var appState
  let list: AppBskyGraphDefs.ListView
  let onNavigate: (ListLocalDestination) -> Void
  let onDelete: () -> Void
  
  var body: some View {
    Button {
      onNavigate(.detail(list.uri))
    } label: {
      ListSummaryRow(list: list)
    }
    .buttonStyle(.plain)
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      Button(role: .destructive) {
        onDelete()
      } label: {
        Label("Delete List", systemImage: "trash")
      }

      Button {
        onNavigate(.edit(list.uri))
      } label: {
        Label("Edit List", systemImage: "pencil")
      }
      .tint(.accentColor)
    }
    .swipeActions(edge: .leading) {
      Button {
        onNavigate(.members(list.uri))
      } label: {
        Label("Manage Members", systemImage: "person.2.badge.gearshape")
      }
      .tint(.accentColor)
    }
    .contextMenu {
      Button {
        onNavigate(.edit(list.uri))
      } label: {
        Label("Edit List", systemImage: "pencil")
      }
      
      Button {
        onNavigate(.members(list.uri))
      } label: {
        Label("Manage Members", systemImage: "person.2.badge.gearshape")
      }
      
      Divider()
      
      Button(role: .destructive) {
        onDelete()
      } label: {
        Label("Delete List", systemImage: "trash")
      }
    }
  }
}

private struct ListsManagerTitleDisplayModifier: ViewModifier {
  let isInline: Bool

  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(isInline ? .inline : .large)
    #else
    content
    #endif
  }
}

#if DEBUG
#Preview("ListsManagerView") {
  NavigationStack {
    ListsManagerView()
  }
  .previewWithAuthenticatedState()
}
#endif
