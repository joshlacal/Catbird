import SwiftUI

/// Shown on the discovery page and in the keyboard's full-screen suggestions.
struct CommunitySearchLink: View {
  let action: () -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.md) {
        CatbirdKindMark(systemImage: "person.3.fill", hue: .laurel)
        VStack(alignment: .leading, spacing: Space.xs) {
          Text("Communities")
            .appFont(AppTextRole.prominentHeading)
            .foregroundStyle(theme.text(.primary))
          Text("Explore public conversations. Suggestions can use your public follows.")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("search.communities.browse")
  }
}

struct CommunitySearchLanding: View {
  @Binding var path: CatbirdNavigationPath
  @Environment(AppState.self) private var appState
  @State private var shortcuts: [CommunityShortcut] = []
  @State private var returningTo: NavigationDestination?
  @AccessibilityFocusState private var focus: NavigationDestination?

  private var activeViewer: String? {
    let viewer = appState.userDID
    return appState.communityAccessCheck(for: viewer)() ? viewer : nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      CommunitySearchLink { open(.communities()) }
        .accessibilityFocused($focus, equals: .communities())
      if let viewer = activeViewer {
        let saved = shortcuts.filter { $0.id.viewerDID == viewer }
        if !saved.isEmpty {
          VStack(alignment: .leading, spacing: 0) {
            CatbirdSectionHeader("Saved on this device")
              .padding(.top, Space.md)
            ForEach(saved.prefix(CommunitySearchSession.limit), id: \.id) { shortcut in
              let destination = NavigationDestination.community(id: shortcut.id)
              CommunityBrowseRow(
                title: shortcut.title, description: shortcut.description, scene: shortcut.sceneTitle,
                symbol: shortcut.symbolName, isSaved: true, open: { open(destination) }
              )
              .padding(.vertical, Space.md)
              .accessibilityFocused($focus, equals: destination)
              .accessibilityIdentifier("search.communities.saved")
            }
          }
          .padding(.horizontal, Space.screenMargin)
        }
      }
    }
    .onChange(of: activeViewer) { _, _ in refreshShortcuts() }
    .onAppear {
      refreshShortcuts()
      guard let returningTo else { return }
      if case .community(let id) = returningTo, !shortcuts.contains(where: { $0.id == id }) {
        focus = .communities()
      } else {
        focus = returningTo
      }
      self.returningTo = nil
    }
  }

  private func open(_ destination: NavigationDestination) {
    if case .community(let id) = destination, id.viewerDID != activeViewer { return }
    returningTo = destination
    path.append(destination)
  }

  /// Reads only local shortcuts. The catalog is never queried on an empty search.
  private func refreshShortcuts() {
    guard let viewer = activeViewer else {
      shortcuts = []
      return
    }
    shortcuts = (try? CommunityShortcutStore().list(viewerDID: viewer)) ?? []
  }
}

struct CommunitySearchMatches: View {
  let search: RefinedSearchViewModel
  let session: CommunitySearchSession
  @Binding var path: CatbirdNavigationPath
  @Environment(AppState.self) private var appState
  @Environment(\.communityServiceOverride) private var serviceOverride
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @AccessibilityFocusState private var focus: NavigationDestination?

  private var current: CommunitySearchRequest? {
    CommunitySearchRequest(search: search, appState: appState)
  }

  var body: some View {
    if let request = current {
      VStack(alignment: .leading, spacing: Space.xs) {
        heading(for: request)
        Text("Catbird receives your submitted search. Suggestions can use your public follows.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("search.communities.disclosure")
        if let model = session.results(for: request) {
          matches(model, request: request)
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .mainContentFrame()
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("search.communities.top")
      .task(id: request) {
        guard !Task.isCancelled else { return }
        load(request)
      }
      .onChange(of: focus) { _, destination in
        session.recordFocus(destination, for: request, path: path)
      }
      .onChange(of: session.suggestionsCoverResults) { _, covered in
        if covered { focus = nil } else { restoreFocus(for: request) }
      }
      .onChange(of: path) { _, _ in restoreFocus(for: request) }
      .onAppear { restoreFocus(for: request) }
    }
  }

  @ViewBuilder
  private func heading(for request: CommunitySearchRequest) -> some View {
    let destination = NavigationDestination.communities(query: request.query)
    let seeAll = CatbirdSectionHeaderAction(title: Text("See all")) {
      open(destination, for: request)
    }
    .accessibilityLabel("See all matching communities")
    .accessibilityFocused($focus, equals: destination)
    .accessibilityIdentifier("search.communities.all")
    if dynamicTypeSize.isAccessibilitySize {
      CatbirdSectionHeader("Communities")
      seeAll
    } else {
      CatbirdSectionHeader("Communities") { seeAll }
    }
  }

  @ViewBuilder
  private func matches(_ model: CommunityDirectoryModel, request: CommunitySearchRequest) -> some View {
    switch model.phase {
    case .idle, .loading:
      BirdSpinner(size: AvatarSize.sm)
        .accessibilityLabel("Searching communities")
    case .empty:
      Group {
        if model.hasMore {
          Text("Choose See all to search the rest of the communities.")
        } else {
          Text("No matching communities.")
        }
      }
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.text(.secondary))
    case .failed, .missing, .stale:
      CatbirdNotice(
        tone: .warning, message: "Couldn’t load communities.", actionTitle: "Retry"
      ) {
        load(request, retry: true)
      }
    case .loaded:
      ForEach(model.rows.prefix(CommunitySearchSession.limit), id: \.id) { row in
        let destination = NavigationDestination.community(id: row.id)
        CommunityBrowseRow(
          title: row.title, description: row.description, scene: row.sceneTitle,
          symbol: row.symbolName, open: { open(destination, for: request) }
        )
        .padding(.vertical, Space.md)
        .accessibilityFocused($focus, equals: destination)
        .accessibilityIdentifier("search.communities.match")
      }
    }
  }

  private func open(_ destination: NavigationDestination, for request: CommunitySearchRequest) {
    guard request == current else { return }
    session.recordFocus(destination, for: request, path: path)
    session.preserveFocus()
    path.append(destination)
  }

  private func restoreFocus(for request: CommunitySearchRequest) {
    guard request == current else { return }
    let model = session.results(for: request)
    let visible = model?.phase == .loaded ? model?.rows.prefix(CommunitySearchSession.limit).map(\.id) ?? [] : []
    if let target = session.takeFocus(for: request, path: path, visible: visible) {
      focus = target
    }
  }

  private func load(_ request: CommunitySearchRequest, retry: Bool = false) {
    guard request == current else { return }
    session.load(
      request, service: appState.communityService(injected: serviceOverride),
      isActive: appState.communityAccessCheck(for: request.viewerDID), retry: retry
    )
  }
}
