import PetrelCatbird
import SwiftUI

/// Browsing and setup use the same moderated reading page. Setup supplies
/// its own selection state. Selecting an interest never implies a follow.
struct CommunityDetailView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.communityServiceOverride) private var serviceOverride
  let id: CommunityIdentity
  var path: Binding<CatbirdNavigationPath>?
  var isSelected: ((CommunityIdentity) -> Bool)?
  var onToggleSelection: ((BlueCatbirdIntelDefs.CommunitySummary) -> Void)?
  var onStaleCatalog: ((CommunityIdentity) -> Void)?
  var returnToSetup: (() -> Void)?
  var ancestors: Set<CommunityIdentity> = []

  var body: some View {
    PlatformAgeProtectedContent(operation: .generalContent) {
      if !appState.isAccountSwitchSuspended {
        if id.isValid && id.viewerDID == appState.userDID {
          CommunityDetailPage(
            id: id, appState: appState,
            service: appState.communityService(injected: serviceOverride),
            path: path, isSelected: isSelected,
            onToggleSelection: onToggleSelection, onStaleCatalog: onStaleCatalog,
            returnToSetup: returnToSetup, ancestors: ancestors
          )
          .id(id)
          .id(CommunityPageScope(appState))
        } else {
          CatbirdEmptyState(
            "Community unavailable",
            message: "Return to Communities to browse with your current account."
          )
        }
      }
    }
    .navigationTitle("Community")
    .platformInlineNavigationTitle()
  }
}

private struct CommunityDetailPage: View {
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase
  @State private var model: CommunityDetailModel
  @State private var service: any CatbirdIntelligenceServicing
  @State private var reload = 0
  @State private var position = ScrollPosition()
  @State private var offset: CGFloat = 0
  @State private var pendingOffset: CGFloat?
  // periphery:ignore - bound via projected value in SwiftUI view body.
  @State private var restoreReviewFocus = false
  @State private var related: CommunityIdentity?
  @State private var findAgain: String?
  @State private var returnTo: CommunityIdentity?
  @AccessibilityFocusState private var focusedRow: CommunityIdentity?
  let path: Binding<CatbirdNavigationPath>?
  let isSelected: ((CommunityIdentity) -> Bool)?
  let onToggleSelection: ((BlueCatbirdIntelDefs.CommunitySummary) -> Void)?
  let onStaleCatalog: ((CommunityIdentity) -> Void)?
  let returnToSetup: (() -> Void)?
  let ancestors: Set<CommunityIdentity>

  init(
    id: CommunityIdentity, appState: AppState, service: any CatbirdIntelligenceServicing,
    path: Binding<CatbirdNavigationPath>?, isSelected: ((CommunityIdentity) -> Bool)?,
    onToggleSelection: ((BlueCatbirdIntelDefs.CommunitySummary) -> Void)?,
    onStaleCatalog: ((CommunityIdentity) -> Void)?, returnToSetup: (() -> Void)?, ancestors: Set<CommunityIdentity>
  ) {
    _model = State(
      initialValue: CommunityDetailModel(
        id: id, service: service, isActive: appState.communityAccessCheck(for: id.viewerDID)))
    _service = State(initialValue: service)
    self.path = path
    self.isSelected = isSelected
    self.onToggleSelection = onToggleSelection
    self.onStaleCatalog = onStaleCatalog
    self.returnToSetup = returnToSetup
    self.ancestors = ancestors
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.lg) {
        if let detail = model.detail, scenePhase != .background {
          CommunityReadingView(
            restoreReviewFocus: $restoreReviewFocus,
            model: model, epoch: model.epoch, detail: detail, service: service, path: path,
            onReady: restorePosition, retryResources: retry,
            isSelected: isSelected?(model.id) ?? false, onToggleSelection: onToggleSelection
          )
          nearby(detail.community)
        } else if model.phase == .idle || model.phase == .loading {
          CommunityLoadingRow(label: "Loading community")
        } else if model.phase == .missing, let returnToSetup {
          VStack(alignment: .leading, spacing: Space.md) {
            CatbirdNotice(title: "Community unavailable", message: "Your other choices haven’t changed.")
            Button("Return to setup", action: returnToSetup)
              .buttonStyle(.catbird(.primary, fullWidth: true))
              .accessibilityIdentifier("community.returnToSetup")
          }
          .padding(.horizontal, Space.screenMargin)
        } else {
          unavailable
        }
      }
      .padding(.vertical, Space.md)
    }
    .background(theme.surface(.canvas))
    .scrollPosition($position)
    .onScrollGeometryChange(for: CGFloat.self) { geometry in
      max(0, geometry.contentOffset.y + geometry.contentInsets.top)
    } action: { _, current in
      if pendingOffset == nil && model.phase == .loaded { offset = current }
    }
    .onDisappear(perform: suspend)
    .onChange(of: model.exampleReload) { _, _ in retry() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { suspend() }
    }
    .task(id: scenePhase == .background ? nil : reload) {
      // Also runs on back navigation. Always obtain fresh membership and
      // post references before asking AppView whether the records are visible.
      guard scenePhase != .background else { return }
      await model.load(onStaleCatalog: onStaleCatalog)
    }
    .refreshable { await model.load(onStaleCatalog: onStaleCatalog) }
    .navigationDestination(item: $related) { neighbor in
      CommunityDetailView(
        id: neighbor, path: path, isSelected: isSelected, onToggleSelection: onToggleSelection,
        onStaleCatalog: onStaleCatalog, returnToSetup: returnToSetup, ancestors: history.visited
      )
    }
    .navigationDestination(item: $findAgain) { query in
      CommunitiesDirectoryView(initialQuery: query, path: path)
    }
  }

  private func suspend() {
    if pendingOffset == nil { pendingOffset = offset }
    model.suspend()
  }

  private func retry() {
    suspend()
    reload += 1
  }

  private func restorePosition() {
    if let pendingOffset {
      if pendingOffset > 0 { position.scrollTo(y: pendingOffset) }
      self.pendingOffset = nil
    }
    if let returnTo {
      focusedRow = returnTo
      self.returnTo = nil
    }
  }

  private var unavailable: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      if let shortcut = model.shortcut {
        CatbirdSectionHeader(
          title: Text(verbatim: shortcut.title),
          subtitle: Text(verbatim: shortcut.description), style: .prominent)
        Text("Last checked \(shortcut.lastVerifiedAt, style: .relative) ago")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
      }
      if model.phase == .missing || model.phase == .stale {
        CatbirdNotice(
          title: "This community may have changed",
          message: "Find it in the current directory to check that it’s still the one you want."
        )
        Button("Find again") {
          let query = CommunityDirectoryModel.recoveryQuery(
            model.shortcut?.title ?? "", sceneTitle: model.shortcut?.sceneTitle ?? "")
          if let path {
            path.wrappedValue.append(NavigationDestination.communities(query: query))
          } else {
            findAgain = query
          }
        }
        .buttonStyle(.catbird(.primary, fullWidth: true))
        .accessibilityIdentifier("community.findAgain")
      } else {
        ErrorStateView(
          message: String(localized: "Couldn’t check this community. Please try again."),
          retryAction: retry
        )
      }
      if model.isSaved {
        Button("Remove shortcut") { model.toggleSaved() }
          .buttonStyle(.catbird(.outline, fullWidth: true))
          .accessibilityIdentifier("community.removeShortcut")
      }
      if model.saveFailed {
        CatbirdNotice(tone: .warning, message: "Couldn’t update the shortcut. Try again.")
      }
    }
    .padding(.horizontal, Space.screenMargin)
  }

  @ViewBuilder
  private func nearby(_ community: BlueCatbirdIntelDefs.CommunitySummary) -> some View {
    let rows = nearbyRows(community)
    if !rows.isEmpty {
      VStack(alignment: .leading, spacing: Space.md) {
        CatbirdSectionHeader("Related communities")
        ForEach(rows) { neighbor in
          CommunityBrowseRow(
            title: neighbor.title, description: neighbor.description,
            scene: neighbor.sceneTitle, symbol: neighbor.symbolName
          ) {
            returnTo = neighbor.id
            if let path, onToggleSelection == nil, history.hasTypedRoute {
              path.wrappedValue.append(NavigationDestination.community(id: neighbor.id))
            } else {
              related = neighbor.id
            }
          }
          .accessibilityIdentifier("community.related.\(neighbor.id.communityID)")
          .accessibilityFocused($focusedRow, equals: neighbor.id)
          CatbirdHairline()
        }
      }
      .padding(.horizontal, Space.screenMargin)
    }
  }

  private var history: CommunityDetailHistory {
    CommunityDetailHistory(current: model.id, ancestors: ancestors, path: path?.wrappedValue)
  }

  private func nearbyRows(_ community: BlueCatbirdIntelDefs.CommunitySummary) -> [CommunityDirectoryRow] {
    let visited = history.visited
    var titles = Set([community.title.localizedLowercase])
    let eligible = model.neighbors.filter { !visited.contains($0.id) }
    let sameScene = eligible.filter { !community.sceneTitle.isEmpty && $0.sceneTitle == community.sceneTitle }
    let adjacent = eligible.filter { !community.macroCategory.isEmpty && $0.macroCategory == community.macroCategory }
    return Array(
      (sameScene + adjacent).filter {
        !$0.title.isEmpty && titles.insert($0.title.localizedLowercase).inserted
      }.prefix(2))
  }
}

extension CommunityDetailModel {
  /// Report only a verified generation change, never a missing community or transient failure.
  func load(onStaleCatalog: ((CommunityIdentity) -> Void)?) async {
    await load()
    if !Task.isCancelled, phase == .stale { onStaleCatalog?(id) }
  }
}

/// A mixed SwiftUI stack (Add Feed) exposes only its depth. Use the local related
/// destination to pass its visited communities along when the typed route is absent.
struct CommunityDetailHistory {
  let hasTypedRoute: Bool
  let visited: Set<CommunityIdentity>

  init(current: CommunityIdentity, ancestors: Set<CommunityIdentity>, path: CatbirdNavigationPath?) {
    let routed = Set(
      (path?.routes ?? []).compactMap { route -> CommunityIdentity? in
        guard case .destination(.community(let identity)) = route else { return nil }
        return identity
      })
    hasTypedRoute = routed.contains(current)
    visited = ancestors.union(routed).union([current])
  }
}
