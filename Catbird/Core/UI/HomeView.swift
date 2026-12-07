import Foundation
import OSLog
import Petrel
import SwiftUI

#if os(iOS)
/// The main home view that displays feeds and handles sidebar/drawer functionality
struct HomeView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.scenePhase) private var scenePhase

  // Navigation and state bindings
  @Binding var selectedFeed: FetchType
  @Binding var currentFeedName: String
  @Binding var isDrawerOpen: Bool
  @Binding var isRootView: Bool

  // Local state
  @State private var showingSettings = false
  @State private var showsAdjacentDetail = false
  
  @State private var showingQuickFilter = false
  @State private var homePostDates: [Date] = []
  @State private var catchUpRefreshTick = 0

  // For logging
  private let id = "home"
  private static let logger = Logger(subsystem: "blue.catbird", category: "HomeView")
  private var logger: Logger { Self.logger }

  var body: some View {
    // Capture appState early to ensure it's available for sheet presentations
    let capturedAppState = appState
    let navigationPath = sceneContext.navigationManager.pathBinding(for: 0)

    ZStack {
      mainNavigationView(navigationPath: navigationPath)
        .sheet(isPresented: $showingSettings) {
          SettingsView()
            .applyAppStateEnvironment(capturedAppState)
            .environment(capturedAppState)
        }
        .sheet(isPresented: $showingQuickFilter) {
          QuickFilterSheet()
            .applyAppStateEnvironment(capturedAppState)
            .environment(capturedAppState)
        }
    }
      .onAppear {
        // Sync isRootView on appear to recover from any stale or pre-populated state
        let expectedIsRoot = navigationPath.wrappedValue.isEmpty || showsAdjacentDetail
        if isRootView != expectedIsRoot {
          isRootView = expectedIsRoot
        }
      }
      .onChange(of: selectedFeed) { oldValue, newValue in
        handleSelectedFeedChange(oldValue: oldValue, newValue: newValue)
      }
      .onChange(of: sceneContext.navigationManager.reselectionCount(for: 0)) { _, _ in
        sceneContext.tabTappedAgain = 0
      }
      .onChange(of: navigationPath.wrappedValue) { oldPath, newPath in
        handleNavigationChange(oldCount: oldPath.count, newCount: newPath.count)
      }
      .onChange(of: isDrawerOpen) { _, newValue in
        // When drawer closes, re-sync isRootView from the tab navigation path
        // to recover from any state corruption during drawer navigation
        if !newValue {
          let tabPathCount = navigationPath.wrappedValue.count
          if (tabPathCount == 0 || showsAdjacentDetail) && !isRootView {
            isRootView = true
            logger.debug("[\(id)] Restored isRootView to true after drawer close")
          }
        }
      }
      .onChange(of: scenePhase) { oldPhase, newPhase in
        if oldPhase != .background && newPhase == .background {
          AskCatbirdSettings.shared.recordFeedVisit(for: appState.userDID)
        } else if newPhase == .active {
          catchUpRefreshTick &+= 1
        }
      }
      .onChange(of: appState.userDID) { _, _ in
        homePostDates = []
        catchUpRefreshTick &+= 1
      }
  }
  
  @ViewBuilder
  private func mainNavigationView(navigationPath: Binding<NavigationPath>) -> some View {
    #if os(macOS)
    NavigationSplitView {
      MacOSFeedsSidebar(
        selectedFeed: $selectedFeed,
        currentFeedName: $currentFeedName
      )
    } detail: {
      NavigationStack(path: navigationPath) {
        feedContentView(navigationPath: navigationPath)
          .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
          .navigationTitle(currentFeedName)
          .ensureNavigationFonts()
          .toolbar {
            trailingToolbarContent
          }
          .navigationDestination(for: NavigationDestination.self) { destination in
            NavigationHandler.viewForDestination(
              destination,
              path: navigationPath,
              appState: appState
            )
            .ensureDeepNavigationFonts()
          }
      }
    }
    .navigationSplitViewStyle(.balanced)
    #else
    AdaptiveDetailNavigationStack(path: navigationPath, onDetailVisibilityChange: { isVisible in
      showsAdjacentDetail = isVisible
      isRootView = navigationPath.wrappedValue.isEmpty || isVisible
    }) { listPath in
      feedContentView(navigationPath: listPath)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        .platformIgnoresSafeArea()
        // Let the navigation content own bar clearance from the first layout.
        .overlay(alignment: .bottomTrailing) {
          HomeComposeOverlayHost(
            isRootView: $isRootView,
            selectedFeed: selectedFeed,
            currentFeedName: currentFeedName
          )
        }
        .navigationTitle(currentFeedName)
        .ensureNavigationFonts()
        #if os(iOS)
        .toolbarTitleDisplayMode(.large)
        #endif
        #if !targetEnvironment(macCatalyst)
        .toolbar {
          leadingToolbarContent
//          centerToolbarContent
          trailingToolbarContent
        }
        #endif
    } destination: { destination, detailPath in
      NavigationHandler.viewForDestination(
        destination,
        path: detailPath,
        appState: appState
      )
      .ensureDeepNavigationFonts()
    }
    #endif
  }
  
  @ViewBuilder
  private func feedContentView(navigationPath: Binding<NavigationPath>) -> some View {
    nativeFeedView(navigationPath: navigationPath)
  }
  
  @ViewBuilder
  private func nativeFeedView(navigationPath: Binding<NavigationPath>) -> some View {
    FeedView(
      fetch: selectedFeed,
      path: navigationPath,
      onPostsUpdated: { posts in
        homePostDates = posts.map(\.createdAt)
      }
    )
    .environment(\.feedHeaderView, homeCatchUpHeader)
  }

  private var isPublicCatchUpFeed: Bool {
    switch selectedFeed {
    case .timeline, .feed:
      return true
    case .list, .author, .likes:
      return false
    }
  }

  private var homeCatchUpHeader: AnyView? {
    _ = catchUpRefreshTick
    let unreadCount = AskCatbirdCatchUpPolicy.recentPostCount(
      in: homePostDates,
      since: AskCatbirdSettings.shared.lastFeedVisitDate(for: appState.userDID)
    )
    guard isPublicCatchUpFeed,
          AskCatbirdCatchUpPolicy.isEligible(
            isCopilotAvailable: CopilotAvailability.isAvailable,
            accountDID: appState.userDID,
            isAccountSwitchSuspended: appState.isAccountSwitchSuspended,
            allowsGeneralContent: appState.ageAccess.allows(.generalContent),
            unreadCount: unreadCount
          ) else {
      return nil
    }
    let accountDID = appState.userDID
    let count = unreadCount
    let feed = selectedFeed
    let feedName = currentFeedName
    return AnyView(
      AskCatbirdCatchUpPill(
        title: AskCatbirdCatchUpPolicy.homeTitle(unreadCount: count),
        onCatchUp: {
          guard appState.userDID == accountDID,
                !appState.isAccountSwitchSuspended,
                appState.ageAccess.allows(.generalContent) else { return }
          AskCatbirdSettings.shared.dismissCatchUp(for: accountDID)
          catchUpRefreshTick &+= 1
          let copilotContext: CopilotContext
          switch feed {
          case .feed(let uri):
            copilotContext = .feed(uri: uri.uriString(), name: feedName)
          default:
            copilotContext = .general
          }
          sceneContext.presentCopilot(
            context: copilotContext,
            initialPrompt: String(
              localized: "Catch me up on what I missed",
              comment: "Auto-sent prompt when tapping the opt-in Home Catch-Up pill."
            ),
            autoSend: true
          )
        },
        onDismiss: {
          guard appState.userDID == accountDID, !appState.isAccountSwitchSuspended else { return }
          AskCatbirdSettings.shared.dismissCatchUp(for: accountDID)
          catchUpRefreshTick &+= 1
        }
      )
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .catbirdMeasure(.feed)
    )
  }
  
  
  private var leadingToolbarContent: some ToolbarContent {
    ToolbarItem(placement: leadingToolbarPlacement) {
      Button(action: {
        isDrawerOpen = true
      }) {
        Image(systemName: "square.grid.3x3.fill")
          .foregroundStyle(isRootView ? Color.accentColor : Color.secondary)
      }
      .disabled(!isRootView)
      .accessibilityLabel("Feed selector")
      .accessibilityHint("Opens feed selection drawer")
    }
  }

  private var leadingToolbarPlacement: ToolbarItemPlacement {
    #if os(iOS)
    .topBarLeading
    #else
    .automatic
    #endif
  }
  
//  private var centerToolbarContent: some ToolbarContent {
//    Group {
      // Filter button to the left of the trailing avatar
//      ToolbarItem(placement: .primaryAction) {
//        Button {
//          showingQuickFilter = true
//        } label: {
//          Image(systemName: hasActiveFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
//            .foregroundStyle(hasActiveFilters ? Color.accentColor : Color.secondary)
//        }
//        .accessibilityLabel("Filter feed")
//        .accessibilityHint("Opens quick filter options")
//      }
//    }
//  }
//
    
  private var hasActiveFilters: Bool {
    let quickFilters = [
      "Only Text Posts",
      "Only Media Posts",
      "Hide Reposts",
      "Hide Replies",
      "Hide Quote Posts",
      "Hide Link Posts"
    ]
    return quickFilters.contains { appState.feedFilterSettings.isFilterEnabled(name: $0) }
  }
  
  private var trailingToolbarContent: some ToolbarContent {
    ToolbarItem(placement: .primaryAction) {
      SettingsAvatarToolbarButton {
        showingSettings = true
      }
    }
  }

  private func handleSelectedFeedChange(oldValue: FetchType, newValue: FetchType) {
    if oldValue != newValue {
      // FeedView now handles its own model updates when feed changes
      logger.debug("[\(id)] Feed changed from \(oldValue.identifier) to \(newValue.identifier)")
    }
  }

  private func handleNavigationChange(oldCount: Int, newCount: Int) {
    let expectedIsRoot = newCount == 0 || showsAdjacentDetail
    if isRootView != expectedIsRoot {
      isRootView = expectedIsRoot
    }

    // Log navigation state changes for debugging
    logger.debug(
      "[\(id)] Navigation changed: oldCount=\(oldCount), newCount=\(newCount), isRootView=\(isRootView)"
    )
  }
}

private struct HomeComposeOverlayHost: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Binding var isRootView: Bool
  let selectedFeed: FetchType
  let currentFeedName: String

  var body: some View {
    if isRootView && sceneContext.navigationManager.currentTabIndex == 0 {
      MainComposeOverlayView(
        selectedFeed: selectedFeed,
        currentFeedName: currentFeedName
      )
    }
  }
}

#Preview("Home View") {
  HomeView(
    selectedFeed: .constant(.timeline),
    currentFeedName: .constant("Following"),
    isDrawerOpen: .constant(false),
    isRootView: .constant(true)
  )
  .previewWithAuthenticatedState()
}
#endif
