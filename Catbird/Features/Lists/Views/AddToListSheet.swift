import SwiftUI
import Petrel
import OSLog
import NukeUI

@MainActor
@Observable
final class AddToListSheetViewModel {
  // MARK: - Properties
  
  private let appState: AppState
  private let userDID: String
  private let logger = Logger(subsystem: "blue.catbird", category: "AddToListSheet")
  
  // Data
  var userLists: [AppBskyGraphDefs.ListView] = []
  var membershipStatus: [String: Bool] = [:] // listURI -> isMember
  private var membershipItemURIs: [String: ATProtocolURI] = [:] // listURI -> listItemURI
  
  // State
  var isLoading = false
  var errorMessage: String?
  var showingError = false
  /// Why the first load failed, when it left nothing to show.
  var loadErrorMessage: String?
  var showingCreateList = false
  
  // Operations
  private var operationsInProgress: Set<String> = []
  
  // MARK: - Computed Properties
  
  var hasLists: Bool {
    !userLists.isEmpty
  }

  var peopleLists: [AppBskyGraphDefs.ListView] {
    userLists.filter { $0.purpose == .appbskygraphdefscuratelist }
  }

  var moderationLists: [AppBskyGraphDefs.ListView] {
    userLists.filter { $0.purpose == .appbskygraphdefsmodlist }
  }

  var otherLists: [AppBskyGraphDefs.ListView] {
    userLists.filter {
      $0.purpose != .appbskygraphdefscuratelist && $0.purpose != .appbskygraphdefsmodlist
    }
  }
  
  // MARK: - Initialization
  
  init(userDID: String, appState: AppState) {
    self.userDID = userDID
    self.appState = appState
  }
  
  // MARK: - Data Loading
  
  @MainActor
  func loadData() async {
    guard !isLoading else { return }
    
    isLoading = true
    errorMessage = nil
    loadErrorMessage = nil
    
    do {
      guard let client = appState.atProtoClient else {
        throw ListError.clientNotInitialized
      }
      
      let actorIdentifier = try ATIdentifier(string: userDID)
      var cursor: String? = nil
      var seenCursors = Set<String>()
      
      repeat {
        // No `purposes`: the AppView already defaults to curate and mod lists.
        let input = AppBskyGraphGetListsWithMembership.Parameters(
          actor: actorIdentifier,
          limit: 100,
          cursor: cursor
        )
        
        let (responseCode, output) = try await client.app.bsky.graph.getListsWithMembership(input: input)
        guard responseCode == 200, let data = output else {
          throw ListError.invalidResponse
        }
        
        // Append rather than replace, so a list created from this sheet while
        // later pages load (inserted in front by `syncCreatedLists`) stays, and a
        // list already shown keeps the membership the user may have toggled.
        var known = Set(userLists.map { $0.uri.description })
        var pageLists: [AppBskyGraphDefs.ListView] = []
        for item in data.listsWithMembership {
          // Exclude reference lists (used in starter packs)
          guard item.list.purpose != .appbskygraphdefsreferencelist else { continue }
          let listURI = item.list.uri.description
          guard known.insert(listURI).inserted else { continue }
          pageLists.append(item.list)
          membershipStatus[listURI] = (item.listItem != nil)
          if let itemURI = item.listItem?.uri {
            membershipItemURIs[listURI] = itemURI
          }
        }
        
        // Progressively fill membership and lists
        userLists.append(contentsOf: pageLists)
        
        if isLoading && !userLists.isEmpty {
          // Dismiss the spinner as soon as there is a list to show; an empty
          // first page shouldn't flash the "no lists" state while more load.
          isLoading = false
        }
        
        // Keep paging through empty pages: the AppView filters list purposes
        // after paging, so a page can be empty and still have a cursor. Stop on
        // a missing cursor, or one already seen, so a repeating server can't
        // loop forever.
        guard let next = data.cursor, !next.isEmpty, seenCursors.insert(next).inserted else { break }
        cursor = next
      } while true
      
      logger.info("Loaded \(self.userLists.count) lists for add-to-list sheet")
    } catch {
      reportLoadFailure(error)
    }
    
    isLoading = false
  }

  /// An alert when some lists already show, otherwise an error in their place.
  private func reportLoadFailure(_ error: Error) {
    guard let reason = ListError.loadFailureReason(error) else { return }
    logger.error("Failed to load lists: \(error.localizedDescription)")
    if hasLists {
      errorMessage = UserFacingError.message(
        for: error,
        action: String(
          localized: "load your lists", comment: "Action phrase when loading lists in AddToListSheet fails")
      )
      showingError = true
    } else {
      loadErrorMessage = reason
    }
  }
  
  /// Picks up lists created from this sheet, which `ListManager` adds to its cache.
  @MainActor
  func syncCreatedLists() {
    let known = Set(userLists.map { $0.uri.description })
    let created = appState.listManager.userLists.filter {
      $0.purpose != .appbskygraphdefsreferencelist && !known.contains($0.uri.description)
    }
    for list in created {
      if membershipStatus[list.uri.description] == nil {
        membershipStatus[list.uri.description] = false
      }
    }
    userLists.insert(contentsOf: created, at: 0)
  }

  /// Inserts a newly created list and automatically adds `userDID` to it.
  @MainActor
  func handleCreatedList(_ list: AppBskyGraphDefs.ListView) async {
    guard list.purpose != .appbskygraphdefsreferencelist else { return }
    let listURI = list.uri.description
    if !userLists.contains(where: { $0.uri.description == listURI }) {
      userLists.insert(list, at: 0)
    }
    if membershipStatus[listURI] != true {
      await toggleMembership(for: listURI)
    }
  }

  // MARK: - List Operations
  
  @MainActor
  func toggleMembership(for listURI: String) async {
    guard !operationsInProgress.contains(listURI) else { return }
    
    operationsInProgress.insert(listURI)
    defer { operationsInProgress.remove(listURI) }
    
    let currentlyMember = membershipStatus[listURI] ?? false
    
    do {
      if currentlyMember {
        // Remove from list
        let itemURI = membershipItemURIs[listURI]
        try await appState.listManager.removeMember(userDID: userDID, from: listURI, listItemURI: itemURI)
        membershipStatus[listURI] = false
        membershipItemURIs.removeValue(forKey: listURI)
        logger.info("Removed user from list: \(listURI)")
      } else {
        // Add to list
        let createdURI = try await appState.listManager.addMember(userDID: userDID, to: listURI, skipDuplicateCheck: true)
        membershipStatus[listURI] = true
        if let createdURI {
          membershipItemURIs[listURI] = createdURI
        }
        logger.info("Added user to list: \(listURI)")
      }
      
    } catch {
      logger.error("Failed to toggle membership: \(error.localizedDescription)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "update list membership", comment: "Action phrase when toggling list membership in AddToListSheet fails")
      ) {
        errorMessage = message
        showingError = true
      }
    }
  }
  
  func isOperationInProgress(for listURI: String) -> Bool {
    operationsInProgress.contains(listURI)
  }
  
  func isMember(of listURI: String) -> Bool {
    membershipStatus[listURI] ?? false
  }
}

struct AddToListSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss
  @State private var viewModel: AddToListSheetViewModel?
  
  let userDID: String
  let userHandle: String
  let userDisplayName: String?
  
  init(userDID: String, userHandle: String, userDisplayName: String? = nil) {
    self.userDID = userDID
    self.userHandle = userHandle
    self.userDisplayName = userDisplayName
  }
  
  var body: some View {
    NavigationStack {
      if let viewModel = viewModel {
        contentView(viewModel: viewModel)
          .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
          .navigationTitle("Add to List")
          .modifier(AddToListInlineTitleModifier())
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Done") {
                dismiss()
              }
              .appFont(AppTextRole.body.weight(.semibold))
            }
            
            ToolbarItem(placement: .primaryAction) {
              Button("New List") {
                viewModel.showingCreateList = true
              }
            }
          }
          .alert("Couldn’t Update List", isPresented: Binding(
            get: { viewModel.showingError },
            set: { viewModel.showingError = $0 }
          )) {
            Button("OK") {
              viewModel.showingError = false
            }
          } message: {
            if let errorMessage = viewModel.errorMessage {
              Text(errorMessage)
            }
          }
          .sheet(isPresented: Binding(
            get: { viewModel.showingCreateList },
            set: { viewModel.showingCreateList = $0 }
          ), onDismiss: {
            viewModel.syncCreatedLists()
          }) {
            CreateListView(isPresentedAsSheet: true) { created in
              await viewModel.handleCreatedList(created)
            }
          }
      } else {
        ProgressView()
      }
    }
    // On the stack, not the placeholder ProgressView: setting `viewModel`
    // removes that view, and SwiftUI would cancel its task mid-request.
    .task {
      guard viewModel == nil else { return }
      let model = AddToListSheetViewModel(userDID: userDID, appState: appState)
      viewModel = model
      await model.loadData()
    }
  }
  
  @ViewBuilder
  private func contentView(viewModel: AddToListSheetViewModel) -> some View {
    if viewModel.isLoading {
      loadingView
    } else if !viewModel.hasLists, let message = viewModel.loadErrorMessage {
      ErrorStateView(
        message: message,
        title: String(localized: "Couldn’t Load Lists"),
        style: .overlay,
        retryAction: { Task { await viewModel.loadData() } }
      )
    } else if !viewModel.hasLists {
      emptyStateView
    } else {
      listsView(viewModel: viewModel)
    }
  }
  
  private var loadingView: some View {
    VStack(spacing: 16) {
      ProgressView()
        .scaleEffect(1.5)
      Text("Loading your lists…")
        .appFont(AppTextRole.headline)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  
  private var emptyStateView: some View {
    CatbirdEmptyState("No Lists Yet", message: "Create your first list to organize and curate accounts.") {
      Button("Create Your First List") {
        viewModel?.showingCreateList = true
      }
      .buttonStyle(.catbird(.primary, size: .md))
    }
  }
  
  @ViewBuilder
  private func listsView(viewModel: AddToListSheetViewModel) -> some View {
    VStack(spacing: 0) {
      // User Info Header
      userInfoHeader
      
      // Lists grouped clearly by purpose so people lists and public moderation lists are never confused
      List {
        if !viewModel.peopleLists.isEmpty {
          Section {
            ForEach(viewModel.peopleLists, id: \.uri) { list in
              listSelectionRow(list: list, viewModel: viewModel)
            }
          } header: {
            Text("People Lists", comment: "Section header for curated people lists in Add to List.")
          }
        }

        if !viewModel.moderationLists.isEmpty {
          Section {
            ForEach(viewModel.moderationLists, id: \.uri) { list in
              listSelectionRow(list: list, viewModel: viewModel)
            }
          } header: {
            Text("Moderation Lists", comment: "Section header for moderation lists in Add to List.")
          } footer: {
            Text("Moderation lists are public and can be used to mute or block everyone on them.")
          }
        }

        if !viewModel.otherLists.isEmpty {
          Section {
            ForEach(viewModel.otherLists, id: \.uri) { list in
              listSelectionRow(list: list, viewModel: viewModel)
            }
          } header: {
            Text("Other Lists", comment: "Section header for miscellaneous lists in Add to List.")
          }
        }
      }
      .modifier(AddToListPlatformStyleModifier())
    }
  }

  private func listSelectionRow(
    list: AppBskyGraphDefs.ListView,
    viewModel: AddToListSheetViewModel
  ) -> some View {
    ListSelectionRow(
      list: list,
      isMember: viewModel.isMember(of: list.uri.description),
      isOperationInProgress: viewModel.isOperationInProgress(for: list.uri.description)
    ) {
      Task {
        await viewModel.toggleMembership(for: list.uri.description)
      }
    }
  }
  
  private var userInfoHeader: some View {
    VStack(spacing: 0) {
      HStack(spacing: Space.md) {
        Circle()
          .fill(catbirdTheme.surface(.elevated))
          .frame(width: AvatarSize.md, height: AvatarSize.md)
          .overlay {
            Text(verbatim: String((userDisplayName ?? userHandle).prefix(1)).localizedUppercase)
              .appFont(AppTextRole.headline.weight(.semibold))
              .foregroundStyle(catbirdTheme.text(.primary))
          }
        
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(userDisplayName ?? userHandle)
            .appFont(AppTextRole.subheadline.weight(.medium))
            .foregroundStyle(catbirdTheme.text(.primary))
          
          Text(verbatim: "@\(userHandle)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }
        
        Spacer()
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.md)
      .background(catbirdTheme.surface(.card))

      CatbirdHairline()
    }
  }
}

struct ListSelectionRow: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  let list: AppBskyGraphDefs.ListView
  let isMember: Bool
  let isOperationInProgress: Bool
  let onToggle: () -> Void
  
  var body: some View {
    HStack(spacing: Space.md) {
      ListAvatarView(list: list, size: AvatarSize.md)
      
      // List Info
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(list.name)
          .appFont(AppTextRole.subheadline.weight(.medium))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)
        
        if let description = list.description, !description.isEmpty {
          Text(description)
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .lineLimit(2)
        }
        
        HStack(spacing: Space.sm) {
          ListPurposeBadge(purpose: list.purpose)

          Text("\(list.listItemCount ?? 0) members", comment: "Number of members on a user list — %1$lld is the member count.")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(catbirdTheme.text(.tertiary))
        }
      }
      
      Spacer()
      
      // Toggle Button
      CatbirdIconButton(
        systemImage: isMember ? "checkmark" : "plus",
        label: isMember
          ? Text("Remove from \(list.name)", comment: "Accessibility label to remove a user from a list — %1$@ is the list name.")
          : Text("Add to \(list.name)", comment: "Accessibility label to add a user to a list — %1$@ is the list name."),
        kind: isMember ? .tonal : .muted,
        size: .sm,
        isLoading: isOperationInProgress,
        action: onToggle
      )
    }
    .contentShape(Rectangle())
    .onTapGesture {
      if !isOperationInProgress {
        onToggle()
      }
    }
  }
}

private struct AddToListInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

private struct AddToListPlatformStyleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.listStyle(.insetGrouped)
    #else
    content.listStyle(.sidebar)
    #endif
  }
}

#if DEBUG
#Preview("AddToListSheet") {
  AddToListSheet(
    userDID: "did:plc:example",
    userHandle: "example.bsky.social",
    userDisplayName: "Example User"
  )
  .previewWithAuthenticatedState()
}
#endif
