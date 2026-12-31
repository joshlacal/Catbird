import Accessibility
import SwiftUI

/// A caller can provide the active tab or sheet path. The standalone catalog
/// uses its enclosing NavigationStack instead of changing the selected tab.
struct CommunitiesDirectoryView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.communityServiceOverride) private var serviceOverride
  var initialQuery: String = ""
  var path: Binding<CatbirdNavigationPath>?

  var body: some View {
    PlatformAgeProtectedContent(operation: .generalContent) {
      if !appState.isAccountSwitchSuspended {
        CommunityDirectoryPage(
          appState: appState,
          initialQuery: initialQuery,
          path: path,
          service: appState.communityService(injected: serviceOverride)
        )
        .id(CommunityPageScope(appState))
      }
    }
    .navigationTitle("Communities")
  }
}

// The same group can move from Explore to Saved while the detail page is
// visible. Give each position its own identity so SwiftUI replaces the row
// and its accessibility actions when the user returns.
enum CommunityDirectoryPosition: Hashable {
  case saved(CommunityIdentity)
  case result(CommunityIdentity)
  case retryPage, more, refresh, end, category

  /// Saved shortcuts can hide rows and a replacement catalog can reuse numeric IDs.
  @MainActor
  static func afterPage(
    in model: CommunityDirectoryModel, visible: [CommunityDirectoryRow], previous: Set<CommunityIdentity>
  ) -> Self? {
    guard model.phase == .loaded || model.phase == .empty || model.phase == .stale else { return nil }
    if model.pageFailed { return .retryPage }
    if let first = visible.first(where: { !previous.contains($0.id) }) { return .result(first.id) }
    if model.repeatedCursor { return .refresh }
    if model.hasMore { return .more }
    return model.rows.isEmpty ? .category : .end
  }
}

extension CommunityShortcut {
  fileprivate var savedPosition: CommunityDirectoryPosition { .saved(id) }
}

private struct CommunityDirectoryPage: View {
  private enum Request: Equatable {
    case first(String, String?)
    case more, retry
  }

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(AppState.self) private var appState
  @Environment(\.communityServiceOverride) private var serviceOverride
  @State private var model: CommunityDirectoryModel
  @State private var draft: String
  @State private var submitted: String
  @State private var request: Request?
  @State private var localDestination: CommunityIdentity?
  @State private var postSearch: CommunityPostSearch?
  @State private var returnTo: CommunityIdentity?
  @AccessibilityFocusState private var focusedRow: CommunityDirectoryPosition?
  private let path: Binding<CatbirdNavigationPath>?

  init(
    appState: AppState,
    initialQuery: String,
    path: Binding<CatbirdNavigationPath>?,
    service: any CatbirdIntelligenceServicing
  ) {
    let viewer = appState.userDID
    _model = State(
      initialValue: CommunityDirectoryModel(
        viewerDID: viewer,
        service: service,
        isActive: appState.communityAccessCheck(for: viewer)
      ))
    self.path = path
    _draft = State(initialValue: initialQuery)
    _submitted = State(initialValue: initialQuery)
    if CommunityDirectoryModel.isCatalogQuery(initialQuery) {
      _request = State(initialValue: .first(initialQuery, nil))
    }
  }

  private var isBrowsing: Bool { submitted.isEmpty && model.category == nil }

  private var rows: [CommunityDirectoryRow] {
    guard isBrowsing else { return model.rows }
    let saved = Set(model.shortcuts.map(\.id))
    return model.rows.filter { !saved.contains($0.id) }
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Space.md) {
        searchField
        if model.saveFailed {
          CatbirdNotice(tone: .warning, message: "Couldn’t update your saved communities. Try again.")
        }
        if isBrowsing && !model.shortcuts.isEmpty {
          saved
        }
        exploreHeader
        if CommunityDirectoryModel.isCatalogQuery(submitted) {
          listing
        } else {
          emptySearch
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.md)
    }
    .background(theme.surface(.canvas))
    .scrollDismissesKeyboard(.interactively)
    .onAppear {
      model.refreshShortcuts()
      if let returnTo {
        let saved = isBrowsing && model.shortcuts.contains { $0.id == returnTo }
        focusedRow = saved ? .saved(returnTo) : .result(returnTo)
        self.returnTo = nil
      }
    }
    .task(id: request) {
      guard let request else { return }
      let paging = request == .more || (request == .retry && model.pageFailed)
      let previous: Set<CommunityIdentity> = paging ? Set(rows.map(\.id)) : []
      switch request {
      case .first(let query, let category): await model.load(query: query, category: category)
      case .more: await model.loadMore()
      case .retry: await model.retry()
      }
      guard !Task.isCancelled, self.request == request else { return }
      self.request = nil
      guard paging, let next = CommunityDirectoryPosition.afterPage(in: model, visible: rows, previous: previous)
      else { return }
      focusedRow = next
      let message: String
      switch next {
      case .retryPage: message = String(localized: "Couldn’t load the next page. Retry page.")
      case .more: message = String(localized: "No new communities on this page.")
      case .refresh: message = String(localized: "The list stopped updating. Refresh to start again.")
      case .category: message = String(localized: "No matching communities. Try another category.")
      default: return
      }
      AccessibilityNotification.Announcement(message).post()
    }
    .refreshable {
      guard request == nil, CommunityDirectoryModel.isCatalogQuery(submitted) else { return }
      await model.load(query: submitted, category: model.category)
    }
    .navigationDestination(item: $localDestination) { id in
      CommunityDetailView(id: id)
    }
    .sheet(item: $postSearch) { search in
      PlatformAgeProtectedContent(operation: .generalContent) {
        if serviceOverride == nil, search.viewerDID == appState.userDID, !appState.isAccountSwitchSuspended {
          CommunityPostSearchSheet(appState: appState, query: search.query)
        }
      }
      .catbirdSheetChrome()
    }
  }

  private var searchField: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdTextField(
        text: $draft,
        prompt: String(localized: "Search communities"),
        leadingSystemImage: "magnifyingglass",
        autocorrectionDisabled: true,
        submitLabel: .search,
        onSubmit: { submit(draft, category: model.category) }
      )
      .accessibilityIdentifier("communities.search")
      .onChange(of: draft) { _, value in
        if value.isEmpty && !submitted.isEmpty { submit("", category: model.category) }
      }
      Text(
        "Catbird receives your submitted search. Suggestions can use your public follows. Saved communities stay on this device."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder
  private var saved: some View {
    CatbirdSectionHeader("Saved on this device")
      .padding(.top, Space.sm)
    ForEach(model.shortcuts, id: \.savedPosition) { shortcut in
      CommunityBrowseRow(
        title: shortcut.title,
        description: shortcut.description,
        scene: shortcut.sceneTitle,
        symbol: shortcut.symbolName,
        isSaved: true,
        open: { open(shortcut.id) }
      )
      .accessibilityFocused($focusedRow, equals: shortcut.savedPosition)
      .accessibilityIdentifier("communities.saved.\(shortcut.id.communityID)")
      .accessibilityAction(named: "Remove shortcut") { model.removeShortcut(shortcut.id) }
      .contextMenu {
        Button("Remove shortcut", systemImage: "bookmark.slash") {
          model.removeShortcut(shortcut.id)
        }
      }
      CatbirdHairline()
    }
  }

  private var exploreHeader: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.sm))
      : AnyLayout(HStackLayout(spacing: Space.sm))
    return layout {
      if submitted.isEmpty {
        CatbirdSectionHeader("Explore")
      } else {
        CatbirdSectionHeader(title: Text("Results for “\(submitted)”"))
      }
      categoryMenu
    }
    .padding(.top, Space.sm)
  }

  private func categoryOption(_ category: String?) -> some View {
    let name = category.map(categoryName) ?? String(localized: "All categories")
    return Button {
      let query = CommunityDirectoryModel.recoveryQuery(submitted)
      if query.isEmpty, draft.trimmingCharacters(in: .whitespacesAndNewlines) == submitted { draft = "" }
      submit(query, category: category)
    } label: {
      if model.category == category {
        Label(name, systemImage: "checkmark")
      } else {
        Text(verbatim: name)
      }
    }
  }

  private var categoryMenu: some View {
    Menu {
      categoryOption(nil)
      ForEach(model.categories, id: \.self) { categoryOption($0) }
    } label: {
      HStack(spacing: Space.xs) {
        Text(verbatim: model.category.map(categoryName) ?? String(localized: "All categories"))
          .appFont(AppTextRole.subheadline.weight(.medium))
          .fixedSize(horizontal: false, vertical: true)
        Image(systemName: "chevron.down")
          .appFont(AppTextRole.footnote)
          .accessibilityHidden(true)
      }
      .foregroundStyle(theme.accentText)
      .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .accessibilityIdentifier("communities.category")
    .accessibilityFocused($focusedRow, equals: .category)
    .disabled(model.categories.isEmpty)
  }
}

// MARK: - Results and continuation

extension CommunityDirectoryPage {
  @ViewBuilder
  private var listing: some View {
    switch model.phase {
    case .loading, .idle:
      CommunityLoadingRow(label: "Loading communities")
    case .failed, .missing:
      ErrorStateView(
        message: String(localized: "Couldn’t load communities. Please try again."),
        retryAction: { request = .retry }
      )
    case .empty, .loaded, .stale:
      if model.phase == .stale {
        CatbirdNotice(
          tone: .warning, message: "Couldn’t refresh. Showing the previous results.",
          actionTitle: "Retry", action: { request = .retry }
        )
        if let date = model.lastLoadedAt {
          Text("Last updated \(date, style: .relative) ago")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
      }
      if model.rows.isEmpty && !model.hasMore && !model.repeatedCursor && !model.pageFailed {
        emptySearch
      }
      ForEach(rows) { row in
        CommunityBrowseRow(
          title: row.title, description: row.description, scene: row.sceneTitle,
          symbol: row.symbolName,
          isSaved: model.shortcuts.contains(where: { $0.id == row.id }),
          open: { open(row.id) }
        )
        .accessibilityFocused($focusedRow, equals: .result(row.id))
        .accessibilityIdentifier("communities.row.\(row.id.communityID)")
        CatbirdHairline()
      }
      continuation
    }
  }

  @ViewBuilder
  private var continuation: some View {
    if model.isLoadingMore {
      CommunityLoadingRow(label: "Loading more communities")
    } else if model.pageFailed {
      CatbirdNotice(tone: .warning, message: "Couldn’t load the next page.")
      Button("Retry page") { request = .retry }
        .buttonStyle(.catbird(.tonal, fullWidth: true))
        .accessibilityIdentifier("communities.retryPage")
        .accessibilityFocused($focusedRow, equals: .retryPage)
    } else if model.repeatedCursor {
      CatbirdNotice(
        message: "There are no new results on this page.",
        actionTitle: "Refresh", action: { submit(submitted, category: model.category) }
      )
      .accessibilityFocused($focusedRow, equals: .refresh)
    } else if model.hasMore {
      Button("Load more") { request = .more }
        .buttonStyle(.catbird(.tonal, fullWidth: true))
        .accessibilityIdentifier("communities.more")
        .accessibilityFocused($focusedRow, equals: .more)
    } else if !model.rows.isEmpty {
      Text("You’ve reached the end.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.md)
        .accessibilityFocused($focusedRow, equals: .end)
    }
  }

  @ViewBuilder
  private var emptySearch: some View {
    if submitted.isEmpty && model.category == nil {
      CatbirdEmptyState("No communities yet", message: "Check back for new conversations.")
    } else {
      CatbirdEmptyState(
        "No matching communities",
        message: "Try a different name or explore the categories."
      ) {
        VStack(spacing: Space.sm) {
          if serviceOverride == nil, !submitted.isEmpty, appState.atProtoClient != nil {
            Button("Search all posts") {
              postSearch = CommunityPostSearch(query: submitted, viewerDID: appState.userDID)
            }
            .buttonStyle(.catbird(.primary))
            .accessibilityIdentifier("communities.searchPosts")
          }
          Button("Browse all categories") {
            submit("", category: nil)
            draft = ""
          }
          .buttonStyle(.catbird(.tonal))
          .accessibilityIdentifier("communities.reset")
        }
      }
    }
  }

  private func categoryName(_ value: String) -> String {
    OnboardingMacroCategory(rawValue: value)?.title ?? value.replacingOccurrences(of: "_", with: " ")
  }

  private func submit(_ text: String, category: String?) {
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    submitted = query
    request = CommunityDirectoryModel.isCatalogQuery(query) ? .first(query, category) : nil
  }

  private func open(_ id: CommunityIdentity) {
    guard id.viewerDID == appState.userDID else { return }
    returnTo = id
    if let path {
      path.wrappedValue.append(NavigationDestination.community(id: id))
    } else {
      localDestination = id
    }
  }
}
