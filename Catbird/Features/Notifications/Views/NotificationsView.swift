import Nuke
import NukeUI
import OSLog
import Petrel
import SwiftUI

struct NotificationsView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState: AppState
  @Environment(\.horizontalSizeClass) private var hSizeClass
  @Environment(\.scenePhase) private var scenePhase
  @State private var viewModel: NotificationsViewModel
  @State private var isTabVisible = false
  @State private var tabAppearTask: Task<Void, Never>?
  @State private var scrollPosition: ScrollPosition = ScrollPosition(idType: String.self)
  @SceneStorage("notifications-scroll-position") private var savedScrollPositionId: String?
  @State private var selectedFilter: NotificationsViewModel.NotificationFilter = .all
  @State private var lastLoadMoreTriggerTime: TimeInterval = .zero
  @State private var circleRefresh = NotificationSupplementRefresh()
  private let loadMoreTriggerDedupInterval: TimeInterval = 0.35
  @State private var openIntervalState: OSSignpostIntervalState?
  @State private var wasBackgrounded = false
  /// Grouped-follow notifications whose follower rows are shown.
  @State private var expandedFollowGroupIDs: Set<String> = []
  /// Grouped notification whose full actor list sheet is open.
  @State private var inspectingActorsGroup: GroupedNotification?
  @State private var isFoldedSpamExpanded = false
  @State private var capturedCatchUpUnreadCount = 0
  @State private var catchUpRefreshTick = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private let hostsNavigationStack: Bool
  private let logger = Logger(subsystem: "blue.catbird", category: "NotificationsView")

  init(appState: AppState, hostsNavigationStack: Bool = true) {
    self.hostsNavigationStack = hostsNavigationStack
    _viewModel = State(wrappedValue: Self.makeModel(appState))
  }

  private static func makeModel(_ state: AppState) -> NotificationsViewModel {
    NotificationsViewModel(
      client: state.atProtoClient,
      notificationManager: state.notificationManager,
      moderationPolicy: state.moderationPolicy,
      useClassicNotifications: FeedExperiencePreferences.useClassicNotifications(for: state.userDID),
      accountDID: state.userDID
    )
  }

  private func reloadExperienceIfNeeded() {
    let account = appState.userDID
    guard
      viewModel.accountDID != account
        || viewModel.useClassicNotifications != FeedExperiencePreferences.useClassicNotifications(for: account)
    else { return }
    tabAppearTask?.cancel()
    circleRefresh.cancel()
    viewModel = Self.makeModel(appState)
    selectedFilter = .all
    inspectingActorsGroup = nil
    expandedFollowGroupIDs.removeAll()
    isFoldedSpamExpanded = false
    savedScrollPositionId = nil
    scrollPosition = ScrollPosition(idType: String.self)
    lastLoadMoreTriggerTime = 0
    if isTabVisible { handleTabAppear() }
  }

  var body: some View {
    let navigationPathBinding = sceneContext.navigationManager.pathBinding(for: 2)

    return navigationStack(using: navigationPathBinding)
    .onChange(of: sceneContext.navigationManager.reselectionCount(for: 2)) { _, _ in
      guard isTabVisible else { return }
      Task {
        startCircleRefresh()
        await viewModel.refreshNotifications()
      }
    }
    .onChange(of: appState.notificationManager.preferences) { _, _ in
      viewModel.preferencesDidChange()
      capturedCatchUpUnreadCount = 0
      catchUpRefreshTick &+= 1
    }
    .onChange(of: viewModel.isLoading) { _, isLoading in
      if !isLoading, let state = openIntervalState {
        PerformanceSignposts.endInterval("NotificationsOpen", state)
        openIntervalState = nil
      }
    }
    .onChange(of: selectedFilter) { _, newFilter in
        inspectingActorsGroup = nil
        expandedFollowGroupIDs.removeAll()
        isFoldedSpamExpanded = false
        savedScrollPositionId = nil
        scrollPosition = ScrollPosition(idType: String.self)
        lastLoadMoreTriggerTime = 0
      Task {
          guard newFilter == selectedFilter else { return }
        await viewModel.setFilter(newFilter)
      }
    }
    .onChange(of: appState.moderationPolicy) { _, policy in
      // The list the view model paginates is the policy-filtered one.
      viewModel.moderationPolicy = policy
    }
    .onChange(of: appState.notificationManager.unreadCount, initial: true) { _, newCount in
      if newCount > capturedCatchUpUnreadCount {
        capturedCatchUpUnreadCount = newCount
      }
    }
      .onReceive(NotificationCenter.default.publisher(for: .notificationsExperienceDidChange)) { event in
        guard event.object as? String == appState.userDID else { return }
        reloadExperienceIfNeeded()
      }
    .onChange(of: appState.userDID) { _, _ in
        reloadExperienceIfNeeded()
      capturedCatchUpUnreadCount = appState.notificationManager.unreadCount
      catchUpRefreshTick &+= 1
    }
    .onAppear {
        reloadExperienceIfNeeded()
      handleTabAppear()
    }
    .task(id: appState.circlesEnabled) {
      if appState.circlesEnabled && isTabVisible {
        startCircleRefresh()
      } else {
        circleRefresh.cancel()
      }
    }
    .onDisappear {
      isTabVisible = false
      tabAppearTask?.cancel()
      tabAppearTask = nil
      circleRefresh.cancel()
    }
    .onChange(of: scenePhase) { _, newPhase in
      if newPhase == .background {
        wasBackgrounded = true
        capturedCatchUpUnreadCount = 0
        return
      }
      guard newPhase == .active, wasBackgrounded else { return }
      wasBackgrounded = false
      capturedCatchUpUnreadCount = max(capturedCatchUpUnreadCount, appState.notificationManager.unreadCount)
      catchUpRefreshTick &+= 1
      // Returning to the app on this tab: show what's new and clear the badge.
      if isTabVisible {
        Task {
          if viewModel.isStale || appState.notificationManager.unreadCount > 0 {
            await viewModel.refreshNotifications()
          }
          try? await viewModel.markNotificationsAsSeen()
        }
      }
    }
    .onChange(of: viewModel.error != nil) { _, hasError in
      // A failed refresh keeps the loaded list on screen and reports the problem as a toast.
      guard hasError, !viewModel.groupedNotifications.isEmpty else { return }
      appState.toastManager.show(ToastItem(
        message: String(
          localized: "Couldn’t refresh notifications",
          comment: "Toast message shown when refreshing notifications fails"
        ),
        icon: "exclamationmark.triangle.fill"))
      viewModel.clearError()
    }
  }

  @MainActor
  private func handleTabAppear() {
    isTabVisible = true
    capturedCatchUpUnreadCount = max(capturedCatchUpUnreadCount, appState.notificationManager.unreadCount)
    viewModel.moderationPolicy = appState.moderationPolicy
    if openIntervalState == nil {
      openIntervalState = PerformanceSignposts.beginInterval("NotificationsOpen")
    }
    startCircleRefresh()

    let appearTime = ContinuousClock.now
    tabAppearTask?.cancel()
    tabAppearTask = Task { @MainActor in
      #if DEBUG
      let shouldSkipInitialLoad = appState.e2eCircleTransport != nil
      #else
      let shouldSkipInitialLoad = false
      #endif

      if !viewModel.hasLoadedOnce {
        if !shouldSkipInitialLoad {
          await viewModel.loadNotifications()
        }
      } else if viewModel.isStale || appState.notificationManager.unreadCount > 0 {
        await viewModel.refreshNotifications()
      }

      if let state = openIntervalState {
        PerformanceSignposts.endInterval("NotificationsOpen", state)
        openIntervalState = nil
      }

      // Let the iOS 26 Liquid Glass tab bar pill settle before clearing the
      // badge (N -> 0), avoiding a UITabBarItem layout reflow mid-spring.
      let settleDelay = Duration.milliseconds(350)
      let elapsed = appearTime.duration(to: .now)
      if elapsed < settleDelay {
        try? await Task.sleep(for: settleDelay - elapsed)
      }
      guard !Task.isCancelled, isTabVisible else { return }
      try? await viewModel.markNotificationsAsSeen()
    }
  }

  @MainActor
  private func startCircleRefresh() {
    guard appState.circlesEnabled else { return }
    let model = appState.circleNotificationsModel
    circleRefresh.start {
      do {
        try await model.refresh()
      } catch {
        // Circle errors stay in the Circle model and never block public activity.
      }
    }
  }

  private var notificationsLeadingPlacement: ToolbarItemPlacement {
    #if os(iOS)
    .topBarLeading
    #else
    .automatic
    #endif
  }

  private var notificationsTrailingPlacement: ToolbarItemPlacement {
    #if os(iOS)
    .topBarTrailing
    #else
    .automatic
    #endif
  }

  @ViewBuilder
  private func navigationStack(using navigationPath: Binding<CatbirdNavigationPath>) -> some View {
    #if os(iOS)
      if hostsNavigationStack {
        AdaptiveDetailNavigationStack(path: navigationPath) { listPath in
          notificationRoot(navigationPath: listPath)
        } destination: { destination, detailPath in
          NavigationHandler.viewForDestination(destination, path: detailPath, appState: appState)
        }
      } else {
        notificationRoot(navigationPath: navigationPath)
    }
    #else
    NavigationStack(path: navigationPath) {
      notificationRoot(navigationPath: navigationPath)
          .modifier(CatbirdRouteDestinationModifier(appState: appState, path: navigationPath))
    }
    #endif
  }

  @ViewBuilder
  private func notificationRoot(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
      notificationContent(navigationPath: navigationPath)
      .safeAreaInset(edge: .top, spacing: 0) {
        if !viewModel.useClassicNotifications {
          NotificationFeedPicker(selection: $selectedFilter)
        }
      }
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        .navigationTitle("Notifications")
      #if os(iOS)
        .toolbarTitleDisplayMode(.large)
      #endif
        #if !targetEnvironment(macCatalyst)
        .toolbar {
          notificationsToolbar(navigationPath: navigationPath)
        }
        #endif
        .sheet(item: $inspectingActorsGroup) { group in
          NotificationActorsSheet(group: group) { did in
            inspectingActorsGroup = nil
            navigationPath.wrappedValue.append(NavigationDestination.profile(did))
          }
        }
  }

  @ToolbarContentBuilder
  private func notificationsToolbar(navigationPath: Binding<CatbirdNavigationPath>) -> some ToolbarContent {
    ToolbarItem(placement: notificationsLeadingPlacement) {
      Menu {
        Button("Notification Settings", systemImage: "gearshape") {
          sceneContext.navigationManager.navigate(to: .settings(.notifications))
        }
        Button("Activity Alerts", systemImage: "bell.badge") {
          navigationPath.wrappedValue.append(NavigationDestination.activitySubscriptions)
        }
        if CopilotAvailability.isAvailable,
           !appState.userDID.isEmpty,
           appState.ageAccess.allows(.generalContent) {
          Divider()
          Button("Ask Catbird", systemImage: "sparkles") {
            let filterValue = selectedFilter == .mentions ? "mentions" : nil
            sceneContext.presentCopilot(
              context: .notifications(filter: filterValue)
            )
          }
        }
      } label: {
        Image(systemName: "gearshape")
          .imageScale(.medium)
      }
      .accessibilityLabel("Notification Options")
      .nuxNudge(id: .activitySubscriptions)
    }

    if viewModel.useClassicNotifications {
      ToolbarItem(placement: .principal) {
        filterPicker
      }
    }

    #if os(iOS)
    ToolbarItem(placement: .primaryAction) {
      SettingsAvatarToolbarButton {
        sceneContext.presentSettings(.home)
      }
    }
    #endif
  }

  @ViewBuilder
  private var filterPicker: some View {
    #if compiler(>=6.4)
    if #available(anyAppleOS 27.0, *) {
      Picker("Filter", selection: $selectedFilter) {
        Text("All", comment: "Notifications filter tab showing all activity").tag(NotificationsViewModel.NotificationFilter.all)
        Text("Mentions", comment: "Notifications filter tab showing only mentions, replies, and quotes").tag(NotificationsViewModel.NotificationFilter.mentions)
      }
      .buttonBorderShape(.capsule)
      .pickerStyle(.tabs)
      .frame(width: hSizeClass == .compact ? 220 : 280, height: 32)
    } else {
      Picker("Filter", selection: $selectedFilter) {
        Text("All").tag(NotificationsViewModel.NotificationFilter.all)
        Text("Mentions").tag(NotificationsViewModel.NotificationFilter.mentions)
      }
      .pickerStyle(.segmented)
      .frame(width: hSizeClass == .compact ? 220 : 280, height: 32)
    }
    #else
    Picker("Filter", selection: $selectedFilter) {
      Text("All").tag(NotificationsViewModel.NotificationFilter.all)
      Text("Mentions").tag(NotificationsViewModel.NotificationFilter.mentions)
    }
    .pickerStyle(.segmented)
    .frame(width: hSizeClass == .compact ? 220 : 280, height: 32)
    #endif
  }

  @ViewBuilder
  private func notificationContent(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
    if !appState.circlesEnabled {
      if let error = viewModel.error, viewModel.groupedNotifications.isEmpty {
        ErrorStateView(
          error: error,
          context: String(
            localized: "Couldn’t load notifications",
            comment: "Error state title when notifications fail to load"
          ),
          retryAction: { Task { await retryLoadNotifications() } }
        )
      } else if (viewModel.isLoading || viewModel.isRefreshing) && viewModel.groupedNotifications.isEmpty {
        loadingView
      } else if viewModel.groupedNotifications.isEmpty && viewModel.foldedSpamNotifications.isEmpty {
        emptyView
      } else {
        notificationsList(navigationPath: navigationPath)
      }
    } else {
      notificationsList(navigationPath: navigationPath)
    }
  }

  private var loadingView: some View {
    VStack {
      ProgressView()
        .scaleEffect(1.5)
      Text("Loading notifications")
        .foregroundColor(.secondary)
        .padding(.top)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var emptyView: some View {
    let message: LocalizedStringResource =
      switch selectedFilter {
      case .all: "Likes, replies, follows, and mentions will show up here."
      case .mentions: "Replies, mentions, and quotes will show up here."
      case .followers: "People who follow you will show up here."
      case .following: "Notifications from people you follow will show up here."
      case .activity: "Turn on post alerts from a profile to see new posts here."
      }
    return CatbirdEmptyState(
      selectedFilter == .mentions ? "Nothing Mentioned Yet" : "All Quiet Here",
      message: message,
      mood: .neutral
    ) {
      VStack(spacing: Space.sm) {
        if viewModel.hasMoreNotifications {
          loadMoreFilteredNotificationsButton
        }

        Button("Refresh") {
          Task {
            await viewModel.refreshNotifications()
          }
        }
        .buttonStyle(.catbird(.primary, size: .md))
      }
    }
  }

  private var eligibleCatchUpUnreadCount: Int? {
    _ = catchUpRefreshTick
    let effectiveCount = max(capturedCatchUpUnreadCount, appState.notificationManager.unreadCount)
    guard AskCatbirdCatchUpPolicy.isEligible(
      isCopilotAvailable: CopilotAvailability.isAvailable,
      accountDID: appState.userDID,
      isAccountSwitchSuspended: appState.isAccountSwitchSuspended,
      allowsGeneralContent: appState.ageAccess.allows(.generalContent),
      unreadCount: effectiveCount
    ) else {
      return nil
    }
    return effectiveCount
  }

  private var loadMoreFilteredNotificationsButton: some View {
    Button {
      Task { await viewModel.loadMoreNotifications() }
    } label: {
      if viewModel.isLoadingMore {
        ProgressView()
      } else {
        Text("Load More")
      }
    }
    .buttonStyle(.catbird(.tonal, size: .md))
    .disabled(viewModel.isLoadingMore)
    .accessibilityIdentifier("notifications.loadMoreFiltered")
  }

  private func notificationSection(index: Int, groups: [IndexedGroupedNotification]) -> LocalizedStringResource? {
    let calendar = Calendar.current
    let today = calendar.isDateInToday(groups[index].group.latestNotification.indexedAt.date)
    if index == 0 { return today ? "Today" : "Earlier" }
    if !today && calendar.isDateInToday(groups[index - 1].group.latestNotification.indexedAt.date) {
      return "Earlier"
    }
    return nil
  }

  @ViewBuilder
  private func notificationsList(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
    // The view model's list already excludes the groups the policy filters
    // (`NotificationModeration`), so row indexes match its pagination threshold.
    let indexedGroups = viewModel.indexedGroupedNotifications

    ScrollViewReader { _ in
      List {
        if appState.circlesEnabled && selectedFilter == .all {
          CircleNotificationsSection(appState: appState, navigationPath: navigationPath)
            .catbirdMeasure(.feed)
            .listSectionSeparator(.hidden, edges: .top)
        }

        if let error = viewModel.error, viewModel.groupedNotifications.isEmpty, appState.circlesEnabled {
          ErrorStateView(
            error: error,
            context: String(
              localized: "Couldn’t load public notifications",
              comment: "Error state title when public Bluesky notifications fail to load"
            ),
            retryAction: { Task { await retryLoadNotifications() } }
          )
          .listRowSeparator(.hidden)
          .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        } else if (viewModel.isLoading || viewModel.isRefreshing)
          && viewModel.groupedNotifications.isEmpty && appState.circlesEnabled {
          HStack {
            Spacer()
            ProgressView("Loading notifications")
            Spacer()
          }
          .padding(.vertical, Space.xl)
          .listRowSeparator(.hidden)
          .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        } else if viewModel.groupedNotifications.isEmpty && viewModel.foldedSpamNotifications.isEmpty && appState.circlesEnabled {
          emptyView
            .padding(.vertical, Space.xxl)
            .listRowSeparator(.hidden)
            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        }
        Section {
          if let catchUpUnreadCount = eligibleCatchUpUnreadCount {
            AskCatbirdCatchUpPill(
              title: AskCatbirdCatchUpPolicy.notificationsTitle(unreadCount: catchUpUnreadCount),
              onCatchUp: {
                let accountDID = appState.userDID
                guard !accountDID.isEmpty,
                      !appState.isAccountSwitchSuspended,
                      appState.ageAccess.allows(.generalContent) else { return }
                AskCatbirdSettings.shared.dismissCatchUp(for: accountDID)
                capturedCatchUpUnreadCount = 0
                catchUpRefreshTick &+= 1
                let filterValue = selectedFilter == .mentions ? "mentions" : nil
                sceneContext.presentCopilot(
                  context: .notifications(filter: filterValue),
                  initialPrompt: String(
                    localized: "Catch me up on my recent notifications",
                    comment: "Auto-sent prompt when tapping the opt-in Notifications Catch-Up pill."
                  ),
                  autoSend: true
                )
              },
              onDismiss: {
                guard !appState.userDID.isEmpty, !appState.isAccountSwitchSuspended else { return }
                AskCatbirdSettings.shared.dismissCatchUp(for: appState.userDID)
                capturedCatchUpUnreadCount = 0
                catchUpRefreshTick &+= 1
              }
            )
            .padding(.horizontal, Space.screenMargin)
            .padding(.vertical, Space.sm)
            .catbirdMeasure(.feed)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
          }

          ForEach(indexedGroups) { item in
            let index = item.index
            let group = item.group
            let isFollowExpanded = expandedFollowGroupIDs.contains(group.id)
            if !viewModel.useClassicNotifications, selectedFilter != .followers,
              let heading = notificationSection(index: index, groups: indexedGroups)
            {
              Text(heading)
                .appFont(AppTextRole.headline)
                .listRowSeparator(.hidden)
                .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
            }
            if selectedFilter == .followers, group.type == .follow || group.type == .followBack,
              let follower = group.notifications.first, group.notifications.count == 1
            {
              FollowGroupFollowerRow(notification: follower, showsDivider: false, leadingIndent: Space.screenMargin) {
                navigationPath.wrappedValue.append(NavigationDestination.profile(follower.author.did.didString()))
              }
              .listRowInsets(EdgeInsets())
              .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
              .onAppear { triggerLoadMoreNotificationsIfNeeded(currentIndex: index) }
            } else {
              NotificationCard(
                group: group,
                onTap: { destination in
                  navigationPath.wrappedValue.append(destination)
                }, path: navigationPath,
                isFollowExpanded: isFollowExpanded,
                onToggleFollowExpanded: { toggleFollowGroup(group.id) },
                onInspectActors: { inspectingActorsGroup = group }
              )
              .equatable()
              .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
              .listRowSeparator(.visible)
              .listRowSeparator(index == 0 ? .hidden : .visible, edges: .top)
              .listRowSeparator(isFollowExpanded ? .hidden : .visible, edges: .bottom)
              .alignmentGuide(.listRowSeparatorLeading) { _ in
                0
              }
              .alignmentGuide(.listRowSeparatorTrailing) { dimension in dimension.width }
              .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
              .onAppear {
                triggerLoadMoreNotificationsIfNeeded(currentIndex: index)
              }
            }

            if isFollowExpanded {
              let followers = group.notifications
              ForEach(followers, id: \.cid) { follower in
                let isLast = follower.cid == followers.last?.cid
                FollowGroupFollowerRow(
                  notification: follower,
                  showsDivider: !isLast,
                  onTap: {
                    navigationPath.wrappedValue.append(
                      NavigationDestination.profile(follower.author.did.didString())
                    )
                  }
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden, edges: .top)
                .listRowSeparator(isLast ? .visible : .hidden, edges: .bottom)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { dimension in dimension.width }
                .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
              }
            }
          }

          if !viewModel.foldedSpamNotifications.isEmpty {
            foldedSpamSection(navigationPath: navigationPath)
          }

          if viewModel.paginationError != nil {
            VStack(spacing: 8) {
              Text("Couldn’t load more notifications.")
                .appSubheadline()
                .foregroundStyle(.secondary)
              Button("Retry") {
                Task { await viewModel.loadMoreNotifications() }
              }
              .buttonStyle(.catbird(.tonal, size: .md))
            }
            .frame(maxWidth: .infinity)
            .padding()
            .catbirdMeasure(.feed)
            .listRowSeparator(.hidden)
            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
          } else if viewModel.hasMoreNotifications {
            HStack {
              Spacer()
              ProgressView()
                .padding()
              Spacer()
            }
            .catbirdMeasure(.feed)
            .id("loadingIndicator")
            .listRowSeparator(.hidden)
            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
            .onAppear {
              // The spinner is the last row; reaching it requests the next page too.
              triggerLoadMoreNotificationsIfNeeded(currentIndex: indexedGroups.count - 1)
            }
          }
        }
        .listSectionSeparator(.hidden, edges: .top)
      }

      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
      .scrollPosition($scrollPosition)
      //      .overlay(alignment: .top) {
      //        if viewModel.isRefreshing {
      //          ProgressView()
      //            .progressViewStyle(.linear)
      //            .transition(.move(edge: .top))
      //        }
      //      }
    }
    .refreshable {
      startCircleRefresh()
      await viewModel.refreshNotifications()
      try? await viewModel.markNotificationsAsSeen()
    }
  }

  @ViewBuilder
  private func foldedSpamSection(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
    FoldedSpamNotificationsRow(
      count: viewModel.foldedSpamCount,
      reasons: viewModel.foldedSpamReasonSummary,
      isExpanded: $isFoldedSpamExpanded
    )
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.sm)
    .catbirdMeasure(.feed)
    .listRowInsets(EdgeInsets())
    .listRowSeparator(.hidden)
    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)

    if isFoldedSpamExpanded {
      ForEach(viewModel.foldedSpamNotifications) { group in
        foldedSpamGroupRows(group: group, navigationPath: navigationPath)
      }
    }
  }

  @ViewBuilder
  private func foldedSpamGroupRows(
    group: GroupedNotification,
    navigationPath: Binding<CatbirdNavigationPath>
  ) -> some View {
    let reasons = viewModel.foldedReasonTitles(for: group)
    let isFollowExpanded = expandedFollowGroupIDs.contains(group.id)
    VStack(alignment: .leading, spacing: Space.xs) {
      if !reasons.isEmpty {
        foldedSpamReasonStrip(reasons)
      }
      NotificationCard(
        group: group,
        onTap: { destination in
          navigationPath.wrappedValue.append(destination)
        }, path: navigationPath,
        isFollowExpanded: isFollowExpanded,
        onToggleFollowExpanded: { toggleFollowGroup(group.id) },
        onInspectActors: { inspectingActorsGroup = group }
      )
      .equatable()
    }
    .listRowInsets(EdgeInsets())
    .listRowSeparator(isFollowExpanded ? .hidden : .visible, edges: .bottom)
    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)

    if isFollowExpanded {
      foldedSpamFollowerRows(for: group, navigationPath: navigationPath)
    }
  }

  private func foldedSpamReasonStrip(_ reasons: [String]) -> some View {
    HStack(spacing: Space.xs) {
      ForEach(reasons.prefix(3), id: \.self) { reason in
        CatbirdBadge(
          Text(reason),
          systemImage: "shield.lefthalf.filled",
          tone: .warning
        )
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.top, Space.sm)
  }

  @ViewBuilder
  private func foldedSpamFollowerRows(
    for group: GroupedNotification,
    navigationPath: Binding<CatbirdNavigationPath>
  ) -> some View {
    let followers = group.notifications
    ForEach(followers, id: \.cid) { follower in
      let isLast = follower.cid == followers.last?.cid
      FollowGroupFollowerRow(
        notification: follower,
        showsDivider: !isLast,
        onTap: {
          navigationPath.wrappedValue.append(
            NavigationDestination.profile(follower.author.did.didString())
          )
        }
      )
      .listRowInsets(EdgeInsets())
      .listRowSeparator(.hidden, edges: .top)
      .listRowSeparator(isLast ? .visible : .hidden, edges: .bottom)
      .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
      .alignmentGuide(.listRowSeparatorTrailing) { dimension in dimension.width }
      .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
    }
  }

  /// Shows or hides a grouped-follow notification's follower rows. They are separate List
  /// rows, so List animates their insertion and the header row never changes height.
  private func toggleFollowGroup(_ groupID: String) {
    Motion.withAnimation(.enter, reduceMotion: reduceMotion) {
      if expandedFollowGroupIDs.contains(groupID) {
        expandedFollowGroupIDs.remove(groupID)
      } else {
        expandedFollowGroupIDs.insert(groupID)
      }
    }
  }

  @MainActor
  private func triggerLoadMoreNotificationsIfNeeded(currentIndex: Int) {
    guard viewModel.shouldLoadMore(afterShowingIndex: currentIndex) else { return }
    
    let now = Date().timeIntervalSinceReferenceDate
    guard now - lastLoadMoreTriggerTime >= loadMoreTriggerDedupInterval else { return }
    
    lastLoadMoreTriggerTime = now
    Task {
      await viewModel.loadMoreNotifications()
    }
  }
  
  private func retryLoadNotifications() async {
    viewModel.clearError()
    if viewModel.groupedNotifications.isEmpty {
      await viewModel.loadNotifications()
    } else {
      await viewModel.refreshNotifications()
    }
  }
}

// MARK: - Notification Card

struct NotificationCard: View, Equatable {
  let group: GroupedNotification
  let onTap: (NavigationDestination) -> Void
  @Binding var path: CatbirdNavigationPath
  /// Whether this grouped-follow card's follower rows are shown (owned by the list).
  var isFollowExpanded: Bool = false
  var onToggleFollowExpanded: () -> Void = {}
  var onInspectActors: () -> Void = {}

  static func == (lhs: NotificationCard, rhs: NotificationCard) -> Bool {
    guard lhs.group.contentFingerprint == rhs.group.contentFingerprint,
          lhs.isFollowExpanded == rhs.isFollowExpanded,
          lhs.group.id == rhs.group.id,
          lhs.group.type == rhs.group.type,
          lhs.group.pageNumber == rhs.group.pageNumber,
          lhs.group.hasUnreadNotifications == rhs.group.hasUnreadNotifications,
          lhs.group.notifications.count == rhs.group.notifications.count,
          lhs.group.subjectPost?.cid == rhs.group.subjectPost?.cid,
          lhs.group.subjectPost?.viewer?.like == rhs.group.subjectPost?.viewer?.like,
          lhs.group.subjectPost?.viewer?.repost == rhs.group.subjectPost?.viewer?.repost,
          lhs.group.parentPost?.cid == rhs.group.parentPost?.cid,
          lhs.group.parentPost?.viewer?.like == rhs.group.parentPost?.viewer?.like,
          lhs.group.parentPost?.viewer?.repost == rhs.group.parentPost?.viewer?.repost
    else {
      return false
    }

    let lhsItems = lhs.group.notifications
    let rhsItems = rhs.group.notifications
    for index in 0..<lhsItems.count {
      if lhsItems[index].cid != rhsItems[index].cid || lhsItems[index].isRead != rhsItems[index].isRead {
        return false
      }
    }

    return true
  }
  @Environment(AppState.self) private var appState: AppState

  @Environment(\.moderationPolicy) private var moderationPolicy
  /// The hidden preview's cause identity the viewer chose to show.
  @State private var revealedModerationFilter: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        if group.type == .follow || group.type == .followBack {
          if group.notifications.count > 1 {
            onToggleFollowExpanded()
          } else {
            if let follower = group.notifications.first {
              onTap(NavigationDestination.profile(follower.author.did.didString()))
            }
          }
        } else {
          handleTap()
        }
      } label: {
        if group.type == .reply || group.type == .quote || group.type == .mention,
          let post = group.subjectPost {
          replyOrQuoteNotificationView(post: post)
        } else {
          standardNotificationView
        }
      }
      .buttonStyle(.plain)
    }
    // Leading 5pt puts icons and reply avatars ~11pt from the edge, the same
    // column as avatars in the home feed, instead of hugging the screen edge.
    .padding(EdgeInsets(top: 0, leading: 5, bottom: 0, trailing: 16))
    .catbirdMeasure(.feed)
    .background(
      group.hasUnreadNotifications ? Color.accentColor.opacity(0.2) : Color.clear
    )
  }

  private func replyOrQuoteNotificationView(post: AppBskyFeedDefs.PostView) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      let (isToYou, parentAuthor) = determineReplyContext()
      PostView(
        post: post,
        grandparentAuthor: parentAuthor,
        isParentPost: false,
        isSelectable: false,
        path: $path,
        appState: appState,
        isToYou: isToYou
      )
    }
    .padding(.top, 6)
    .contentShape(Rectangle())
  }

  /// Determines if the reply is to the current user and who the parent author is
  private func determineReplyContext() -> (isToYou: Bool, parentAuthor: AppBskyActorDefs.ProfileViewBasic?) {
    // Only check for reply notifications
    guard group.type == .reply else {
      return (false, nil)
    }

    // Get the parent post from the group (fetched in ViewModel)
    guard let parentPost = group.parentPost else {
      return (false, nil)
    }

    // Check if the parent post author is the current user
    let currentUserDid = appState.userDID
    let isReplyToCurrentUser = parentPost.author.did.didString() == currentUserDid

    if isReplyToCurrentUser {
      // Reply is to the current user, show "Replied to you"
      return (true, nil)
    } else {
      // Reply is to someone else, show "Replied to @handle"
      return (false, parentPost.author)
    }
  }

  private var standardNotificationView: some View {
    HStack(alignment: .top, spacing: 12) {
      NotificationIcon(type: group.type)
        .frame(width: 50, alignment: .trailing)

      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .center) {
          if (group.type == .follow || group.type == .followBack) && group.notifications.count > 1 {
            HStack(spacing: 3) {
              AvatarStack(
                notifications: group.notifications,
                onInspectActors: onToggleFollowExpanded
              )

              Image(
                systemName: isFollowExpanded ? "chevron.up.circle.fill" : "chevron.down.circle.fill"
              )
              .foregroundStyle(Color.secondary)
              .appFont(size: 18)
              .padding(.leading, 5)
            }
          } else {
            AvatarStack(
              notifications: group.notifications,
              onInspectActors: group.notifications.count > 3 ? onInspectActors : nil
            )
          }

          Spacer()
          Text(formatTimeAgo(from: group.latestNotification.indexedAt.date))
            .appSubheadline()
            .themedText(appState.themeManager, style: .secondary, appSettings: appState.appSettings)
            .accessibilityLabel(formatTimeAgo(from: group.latestNotification.indexedAt.date, forAccessibility: true))

        }

        notificationText
          .lineLimit(nil)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 4)
          .accessibilityLabel(notificationAccessibilityLabel)

        if shouldShowPostPreview {
          postPreview
            .padding(.top, 4)
        }
      }
    }
    .padding(.vertical, 12)
    .contentShape(Rectangle())
  }

  /// Resolves an actor's display name (falling back to `@handle`, then localized `"Someone"`).
  private func actorDisplayName(for author: AppBskyActorDefs.ProfileView?) -> String {
    if let displayName = author?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty {
      return displayName
    } else if let handle = author?.handle {
      return "@\(handle.description)"
    }
    return String(
      localized: "Someone",
      comment: "Fallback actor name when a notification author's profile name is unavailable"
    )
  }

  /// Styled `Text` for a notification actor: bold name plus optional inline verification badge.
  private func styledActorText(for author: AppBskyActorDefs.ProfileView?, bodyFont: Font) -> Text {
    var actorText = Text(actorDisplayName(for: author)).font(bodyFont.bold())
    if let author,
       let badge = VerificationBadge.inlineText(
         for: author.verification,
         did: author.did,
         hideBadges: appState.preferencesManager.hideVerificationBadges
       ) {
      actorText = actorText + Text(verbatim: " ") + badge
    }
    return actorText
  }

  /// Spoken actor name for VoiceOver, including verification status when present.
  private func spokenActorName(for author: AppBskyActorDefs.ProfileView?) -> String {
    let name = actorDisplayName(for: author)
    if let author,
       let kind = VerificationBadge.kind(
         for: author.verification,
         did: author.did,
         hideBadges: appState.preferencesManager.hideVerificationBadges
       ) {
      return String(
        localized: "\(name), \(kind.accessibilityLabel)",
        comment: "VoiceOver actor name with verification status. %1$@ is the actor's name, %2$@ is the verification badge description."
      )
    }
    return name
  }

  /// Composed `Text` for the notification sentence using single localized templates so
  /// translators can reorder actor names and counts across languages (Japanese, Korean,
  /// Arabic, German, Spanish) while keeping bold actor styling and inline verification badges.
  private var notificationText: Text {
    let bodyFont = appState.fontManager.fontForTextRole(.body)
    let count = group.displayCount
    let firstActor = styledActorText(for: group.notifications.first?.author, bodyFont: bodyFont)

    if let summary = multiplePostSummary { return Text(summary) }
    let sentence: Text
    switch group.type {
    case .activitySubscription:
      if count <= 1 {
        sentence = Text(
          "\(firstActor) shared a new post",
          comment: "Notification summary when a subscribed account shares one new post. %@ is the author's name."
        )
      } else {
        sentence = Text(
          "\(firstActor) shared \(count) new posts",
          comment: "Notification summary when a subscribed account shares new posts. %1$@ is the author's name, %2$lld is the post count."
        )
      }
    case .verified:
      sentence = Text(
        "\(firstActor) verified your account",
        comment: "Notification summary when a verifier verifies the user's account. %@ is the verifier's name."
      )
    case .unverified:
      sentence = Text(
        "\(firstActor) removed their verification from your account",
        comment: "Notification summary when a verifier removes verification from the user's account. %@ is the verifier's name."
      )
    case .contactMatch:
      sentence = Text(
        "\(firstActor) is on Bluesky",
        comment: "Notification summary when a contact joins Bluesky. %@ is the contact's name."
      )
    case .like:
      if count == 2 {
        let secondActor = styledActorText(for: group.notifications[1].author, bodyFont: bodyFont)
        sentence = Text(
          "\(firstActor) and \(secondActor) liked your post",
          comment: "Notification summary when two people liked the user's post. %1$@ is the first person's name, %2$@ is the second person's name."
        )
      } else if count > 2 {
        let others = count - 1
        sentence = Text(
          "\(firstActor) and \(others) others liked your post",
          comment: "Notification summary when multiple people liked the user's post. %1$@ is the first person's name, %2$lld is the number of additional people."
        )
      } else {
        sentence = Text(
          "\(firstActor) liked your post",
          comment: "Notification summary when one person liked the user's post. %@ is the person's name."
        )
      }
    case .repost:
      if count == 2 {
        let secondActor = styledActorText(for: group.notifications[1].author, bodyFont: bodyFont)
        sentence = Text(
          "\(firstActor) and \(secondActor) reposted your post",
          comment: "Notification summary when two people reposted the user's post. %1$@ is the first person's name, %2$@ is the second person's name."
        )
      } else if count > 2 {
        let others = count - 1
        sentence = Text(
          "\(firstActor) and \(others) others reposted your post",
          comment: "Notification summary when multiple people reposted the user's post. %1$@ is the first person's name, %2$lld is the number of additional people."
        )
      } else {
        sentence = Text(
          "\(firstActor) reposted your post",
          comment: "Notification summary when one person reposted the user's post. %@ is the person's name."
        )
      }
    case .likeViaRepost:
      if count == 2 {
        let secondActor = styledActorText(for: group.notifications[1].author, bodyFont: bodyFont)
        sentence = Text(
          "\(firstActor) and \(secondActor) liked your repost",
          comment: "Notification summary when two people liked the user's repost. %1$@ is the first person's name, %2$@ is the second person's name."
        )
      } else if count > 2 {
        let others = count - 1
        sentence = Text(
          "\(firstActor) and \(others) others liked your repost",
          comment: "Notification summary when multiple people liked the user's repost. %1$@ is the first person's name, %2$lld is the number of additional people."
        )
      } else {
        sentence = Text(
          "\(firstActor) liked your repost",
          comment: "Notification summary when one person liked the user's repost. %@ is the person's name."
        )
      }
    case .repostViaRepost:
      if count == 2 {
        let secondActor = styledActorText(for: group.notifications[1].author, bodyFont: bodyFont)
        sentence = Text(
          "\(firstActor) and \(secondActor) reposted your repost",
          comment: "Notification summary when two people reposted the user's repost. %1$@ is the first person's name, %2$@ is the second person's name."
        )
      } else if count > 2 {
        let others = count - 1
        sentence = Text(
          "\(firstActor) and \(others) others reposted your repost",
          comment: "Notification summary when multiple people reposted the user's repost. %1$@ is the first person's name, %2$lld is the number of additional people."
        )
      } else {
        sentence = Text(
          "\(firstActor) reposted your repost",
          comment: "Notification summary when one person reposted the user's repost. %@ is the person's name."
        )
      }
    case .follow:
      if count == 2 {
        let secondActor = styledActorText(for: group.notifications[1].author, bodyFont: bodyFont)
        sentence = Text(
          "\(firstActor) and \(secondActor) followed you",
          comment: "Notification summary when two people followed the user. %1$@ is the first person's name, %2$@ is the second person's name."
        )
      } else if count > 2 {
        let others = count - 1
        sentence = Text(
          "\(firstActor) and \(others) others followed you",
          comment: "Notification summary when multiple people followed the user. %1$@ is the first person's name, %2$lld is the number of additional people."
        )
      } else {
        sentence = Text(
          "\(firstActor) followed you",
          comment: "Notification summary when one person followed the user. %@ is the person's name."
        )
      }
    case .followBack:
      if count == 2 {
        let secondActor = styledActorText(for: group.notifications[1].author, bodyFont: bodyFont)
        sentence = Text(
          "\(firstActor) and \(secondActor) followed you back",
          comment: "Notification summary when two people followed the user back. %1$@ is the first person's name, %2$@ is the second person's name."
        )
      } else if count > 2 {
        let others = count - 1
        sentence = Text(
          "\(firstActor) and \(others) others followed you back",
          comment: "Notification summary when multiple people followed the user back. %1$@ is the first person's name, %2$lld is the number of additional people."
        )
      } else {
        sentence = Text(
          "\(firstActor) followed you back",
          comment: "Notification summary when one person followed the user back. %@ is the person's name."
        )
      }
    case .mention:
      if count == 2 {
        let secondActor = styledActorText(for: group.notifications[1].author, bodyFont: bodyFont)
        sentence = Text(
          "\(firstActor) and \(secondActor) mentioned you",
          comment: "Notification summary when two people mentioned the user. %1$@ is the first person's name, %2$@ is the second person's name."
        )
      } else if count > 2 {
        let others = count - 1
        sentence = Text(
          "\(firstActor) and \(others) others mentioned you",
          comment: "Notification summary when multiple people mentioned the user. %1$@ is the first person's name, %2$lld is the number of additional people."
        )
      } else {
        sentence = Text(
          "\(firstActor) mentioned you in a post",
          comment: "Notification summary when one person mentioned the user in a post. %@ is the person's name."
        )
      }
    case .reply:
      if count == 2 {
        let secondActor = styledActorText(for: group.notifications[1].author, bodyFont: bodyFont)
        sentence = Text(
          "\(firstActor) and \(secondActor) replied",
          comment: "Notification summary when two people replied to the user. %1$@ is the first person's name, %2$@ is the second person's name."
        )
      } else if count > 2 {
        let others = count - 1
        sentence = Text(
          "\(firstActor) and \(others) others replied",
          comment: "Notification summary when multiple people replied to the user. %1$@ is the first person's name, %2$lld is the number of additional people."
        )
      } else {
        sentence = Text(
          "\(firstActor) replied to your post",
          comment: "Notification summary when one person replied to the user's post. %@ is the person's name."
        )
      }
    case .quote:
      if count == 2 {
        let secondActor = styledActorText(for: group.notifications[1].author, bodyFont: bodyFont)
        sentence = Text(
          "\(firstActor) and \(secondActor) quoted",
          comment: "Notification summary when two people quoted the user. %1$@ is the first person's name, %2$@ is the second person's name."
        )
      } else if count > 2 {
        let others = count - 1
        sentence = Text(
          "\(firstActor) and \(others) others quoted",
          comment: "Notification summary when multiple people quoted the user. %1$@ is the first person's name, %2$lld is the number of additional people."
        )
      } else {
        sentence = Text(
          "\(firstActor) quoted your post",
          comment: "Notification summary when one person quoted the user's post. %@ is the person's name."
        )
      }
    case .starterpackJoined:
      if count == 2 {
        let secondActor = styledActorText(for: group.notifications[1].author, bodyFont: bodyFont)
        sentence = Text(
          "\(firstActor) and \(secondActor) signed up with your starter pack",
          comment: "Notification summary when two people signed up using the user's starter pack. %1$@ is the first person's name, %2$@ is the second person's name."
        )
      } else if count > 2 {
        let others = count - 1
        sentence = Text(
          "\(firstActor) and \(others) others signed up with your starter pack",
          comment: "Notification summary when multiple people signed up using the user's starter pack. %1$@ is the first person's name, %2$lld is the number of additional people."
        )
      } else {
        sentence = Text(
          "\(firstActor) signed up with your starter pack",
          comment: "Notification summary when one person signed up using the user's starter pack. %@ is the person's name."
        )
      }
    case .feedgenLike:
      if count == 2 {
        let secondActor = styledActorText(for: group.notifications[1].author, bodyFont: bodyFont)
        sentence = Text(
          "\(firstActor) and \(secondActor) liked your custom feed",
          comment: "Notification summary when two people liked the user's custom feed. %1$@ is the first person's name, %2$@ is the second person's name."
        )
      } else if count > 2 {
        let others = count - 1
        sentence = Text(
          "\(firstActor) and \(others) others liked your custom feed",
          comment: "Notification summary when multiple people liked the user's custom feed. %1$@ is the first person's name, %2$lld is the number of additional people."
        )
      } else {
        sentence = Text(
          "\(firstActor) liked your custom feed",
          comment: "Notification summary when one person liked the user's custom feed. %@ is the person's name."
        )
      }
    }

    return sentence.font(bodyFont)
  }

  /// VoiceOver-friendly version of the notification sentence using the same localized templates.
  /// `Text(Image:)` does not narrate the badge, so we include the badge's spoken label in each actor name.
  private var multiplePostSummary: String? {
    let count = group.relatedPostURIs.count
    guard count > 1 else { return nil }
    let actor = spokenActorName(for: group.notifications.first?.author)
    switch group.type {
    case .like: return String(localized: "\(actor) liked \(count) of your posts")
    case .repost: return String(localized: "\(actor) reposted \(count) of your posts")
    case .likeViaRepost: return String(localized: "\(actor) liked \(count) posts you reposted")
    case .repostViaRepost: return String(localized: "\(actor) reposted \(count) posts you reposted")
    default: return nil
    }
  }

  private var notificationAccessibilityLabel: String {
    if let summary = multiplePostSummary { return summary }
    let count = group.displayCount
    let firstActor = spokenActorName(for: group.notifications.first?.author)

    switch group.type {
    case .activitySubscription:
      return count <= 1
        ? String(localized: "\(firstActor) shared a new post")
        : String(localized: "\(firstActor) shared \(count) new posts")
    case .verified:
      return String(localized: "\(firstActor) verified your account")
    case .unverified:
      return String(localized: "\(firstActor) removed their verification from your account")
    case .contactMatch:
      return String(localized: "\(firstActor) is on Bluesky")
    case .like:
      if count == 2 {
        let secondActor = spokenActorName(for: group.notifications[1].author)
        return String(localized: "\(firstActor) and \(secondActor) liked your post")
      } else if count > 2 {
        return String(localized: "\(firstActor) and \(count - 1) others liked your post")
      }
      return String(localized: "\(firstActor) liked your post")
    case .repost:
      if count == 2 {
        let secondActor = spokenActorName(for: group.notifications[1].author)
        return String(localized: "\(firstActor) and \(secondActor) reposted your post")
      } else if count > 2 {
        return String(localized: "\(firstActor) and \(count - 1) others reposted your post")
      }
      return String(localized: "\(firstActor) reposted your post")
    case .likeViaRepost:
      if count == 2 {
        let secondActor = spokenActorName(for: group.notifications[1].author)
        return String(localized: "\(firstActor) and \(secondActor) liked your repost")
      } else if count > 2 {
        return String(localized: "\(firstActor) and \(count - 1) others liked your repost")
      }
      return String(localized: "\(firstActor) liked your repost")
    case .repostViaRepost:
      if count == 2 {
        let secondActor = spokenActorName(for: group.notifications[1].author)
        return String(localized: "\(firstActor) and \(secondActor) reposted your repost")
      } else if count > 2 {
        return String(localized: "\(firstActor) and \(count - 1) others reposted your repost")
      }
      return String(localized: "\(firstActor) reposted your repost")
    case .follow:
      if count == 2 {
        let secondActor = spokenActorName(for: group.notifications[1].author)
        return String(localized: "\(firstActor) and \(secondActor) followed you")
      } else if count > 2 {
        return String(localized: "\(firstActor) and \(count - 1) others followed you")
      }
      return String(localized: "\(firstActor) followed you")
    case .followBack:
      if count == 2 {
        let secondActor = spokenActorName(for: group.notifications[1].author)
        return String(localized: "\(firstActor) and \(secondActor) followed you back")
      } else if count > 2 {
        return String(localized: "\(firstActor) and \(count - 1) others followed you back")
      }
      return String(localized: "\(firstActor) followed you back")
    case .mention:
      if count == 2 {
        let secondActor = spokenActorName(for: group.notifications[1].author)
        return String(localized: "\(firstActor) and \(secondActor) mentioned you")
      } else if count > 2 {
        return String(localized: "\(firstActor) and \(count - 1) others mentioned you")
      }
      return String(localized: "\(firstActor) mentioned you in a post")
    case .reply:
      if count == 2 {
        let secondActor = spokenActorName(for: group.notifications[1].author)
        return String(localized: "\(firstActor) and \(secondActor) replied")
      } else if count > 2 {
        return String(localized: "\(firstActor) and \(count - 1) others replied")
      }
      return String(localized: "\(firstActor) replied to your post")
    case .quote:
      if count == 2 {
        let secondActor = spokenActorName(for: group.notifications[1].author)
        return String(localized: "\(firstActor) and \(secondActor) quoted")
      } else if count > 2 {
        return String(localized: "\(firstActor) and \(count - 1) others quoted")
      }
      return String(localized: "\(firstActor) quoted your post")
    case .starterpackJoined:
      if count == 2 {
        let secondActor = spokenActorName(for: group.notifications[1].author)
        return String(localized: "\(firstActor) and \(secondActor) signed up with your starter pack")
      } else if count > 2 {
        return String(localized: "\(firstActor) and \(count - 1) others signed up with your starter pack")
      }
      return String(localized: "\(firstActor) signed up with your starter pack")
    case .feedgenLike:
      if count == 2 {
        let secondActor = spokenActorName(for: group.notifications[1].author)
        return String(localized: "\(firstActor) and \(secondActor) liked your custom feed")
      } else if count > 2 {
        return String(localized: "\(firstActor) and \(count - 1) others liked your custom feed")
      }
      return String(localized: "\(firstActor) liked your custom feed")
    }
  }

  private var shouldShowPostPreview: Bool {
    switch group.type {
    case .like, .repost, .likeViaRepost, .repostViaRepost, .activitySubscription:
      return group.subjectPost != nil
    default: return false
    }
  }

  /// The subject post, under the feed-row rules: a hidden row when the policy
  /// filters it, else the body gate over text and media, with the media
  /// thumbnails behind a compact media gate.
  @ViewBuilder
  private var postPreview: some View {
    if let post = group.subjectPost {
      let moderation = PostModerationPresentation.make(post: post, policy: moderationPolicy)
      if moderation.hidesRow && revealedModerationFilter != moderation.filterIdentity {
        ModerationHiddenPostRow(presentation: moderation) {
          revealedModerationFilter = moderation.filterIdentity
        }
      } else {
        VStack(alignment: .leading, spacing: 6) {
          if moderation.hidesRow {
            // A shown hidden preview keeps its cause in view and can be hidden again.
            ModerationRevealedPostBar(presentation: moderation) {
              revealedModerationFilter = nil
            }
          }
          ModerationContentGate(ui: moderation.body) {
            postPreviewBody(post, moderation: moderation)
          }
        }
      }
    }
  }

  @ViewBuilder
  private func postPreviewBody(_ post: AppBskyFeedDefs.PostView, moderation: PostModerationPresentation) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        ContentLabelView(causes: moderation.chips)

        if let feedPost = post.record.decoded(AppBskyFeedPost.self),
          !feedPost.text.isEmpty {
          Text(feedPost.text)
            .appBody()
            .themedText(appState.themeManager, style: .secondary, appSettings: appState.appSettings)
            .lineLimit(3)
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        // Show media thumbnails if available
        let thumbnails = extractMediaThumbnails(from: post)
        if !thumbnails.isEmpty {
          ModerationMediaGate(ui: moderation.media, style: .compact) {
            NotificationMediaThumbnail(thumbnails: thumbnails)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }

        // Show quoted post text for record embeds (without media)
        if thumbnails.isEmpty, let embed = post.embed {
          switch embed {
          case .appBskyEmbedRecordView, .appBskyEmbedRecordWithMediaView:
            quotedPreview(in: post)

          case .appBskyEmbedExternalView(let external):
            // Show external link info if no thumbnail available
            if thumbnails.isEmpty {
              HStack(spacing: 8) {
                Image(systemName: "link")
                  .foregroundStyle(.secondary)
                  .appFont(AppTextRole.caption)
                
                Text(external.external.title ?? external.external.uri.uriString())
                  .appBody()
                  .themedText(appState.themeManager, style: .secondary, appSettings: appState.appSettings)
                  .lineLimit(1)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
            
          default:
            EmptyView()
          }
        }
      }
  }

  /// The quoted post's text under the quote's own decision: a `!hide`, `!warn`
  /// or labeler `blurs: content` label on the quoted post or its author gates
  /// it here as `RecordEmbedView` does in feeds. The parent's decision carries
  /// these causes downgraded, so its body gate never covers them.
  @ViewBuilder
  private func quotedPreview(in post: AppBskyFeedDefs.PostView) -> some View {
    if let quoted = PostModerationPresentation.quotedRecord(in: post),
      let quotedPost = quoted.value.decoded(AppBskyFeedPost.self) {
      let quote = PostModerationPresentation.make(quoted: quoted, policy: moderationPolicy)
      ModerationContentGate(ui: quote.body) {
        Text("Quoted: \(quotedPost.text)")
          .appBody()
          .themedText(appState.themeManager, style: .secondary, appSettings: appState.appSettings)
          .lineLimit(2)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private func handleTap() {
    if group.relatedPostURIs.count > 1 {
      onTap(.notificationActivity(Array(group.relatedPostURIs.prefix(25))))
      return
    }
    switch group.type {
    case .like, .repost:
      if let post = group.subjectPost {
        onTap(NavigationDestination.post(post.uri))
      } else if let reasonSubject = group.notifications.first?.reasonSubject {
        onTap(NavigationDestination.post(reasonSubject))
      }
    case .likeViaRepost, .repostViaRepost:
      if let post = group.subjectPost {
        onTap(NavigationDestination.post(post.uri))
      } else if let resolvedURI = Self.resolvedViaRepostPostURI(from: group.notifications.first) {
        onTap(NavigationDestination.post(resolvedURI))
      }
    case .follow, .followBack:
      if let follower = group.notifications.first {
        onTap(NavigationDestination.profile(follower.author.did.didString()))
      }
    case .reply, .quote, .mention:
      if let post = group.subjectPost {
        onTap(NavigationDestination.post(post.uri))
      } else if let uri = group.notifications.first?.uri {
        onTap(NavigationDestination.post(uri))
      }
    case .activitySubscription:
      var uniqueURIs: [ATProtocolURI] = []
      for notification in group.notifications {
        if !uniqueURIs.contains(notification.uri) {
          uniqueURIs.append(notification.uri)
          if uniqueURIs.count == 25 { break }
        }
      }
      if uniqueURIs.isEmpty {
        if let post = group.subjectPost {
          uniqueURIs = [post.uri]
        } else if let uri = group.notifications.first?.uri {
          uniqueURIs = [uri]
        }
      }
      if uniqueURIs.count == 1 {
        onTap(NavigationDestination.post(uniqueURIs[0]))
      } else if !uniqueURIs.isEmpty {
        onTap(NavigationDestination.notificationActivity(uniqueURIs))
      }
    case .starterpackJoined:
      if let starterPackURI = group.notifications.first?.reasonSubject {
        onTap(NavigationDestination.starterPack(starterPackURI))
      }
    case .verified, .unverified, .contactMatch:
      if let actor = group.notifications.first {
        onTap(NavigationDestination.profile(actor.author.did.didString()))
      }
    case .feedgenLike:
      if let feedURI = group.notifications.first?.reasonSubject {
        onTap(NavigationDestination.feed(feedURI))
      }
    }
  }
  
  /// Resolves the original post URI for a like-via-repost or repost-via-repost notification
  /// when `subjectPost` wasn't hydrated, avoiding navigating to the repost record URI itself.
  static func resolvedViaRepostPostURI(
    from notification: AppBskyNotificationListNotifications.Notification?
  ) -> ATProtocolURI? {
    guard let notification else { return nil }
    if let record = notification.record.erasedValue {
      if let likeRecord = record as? AppBskyFeedLike {
        return likeRecord.subject.uri
      }
      if let repostRecord = record as? AppBskyFeedRepost {
        return repostRecord.subject.uri
      }
    }
    if let reasonSubject = notification.reasonSubject,
       reasonSubject.uriString().contains("/app.bsky.feed.post/") {
      return reasonSubject
    }
    return nil
  }

  /// Extracts media thumbnail information from post embeds
  private func extractMediaThumbnails(from post: AppBskyFeedDefs.PostView) -> [MediaThumbnailInfo] {
    guard let embed = post.embed else { return [] }
    
    var thumbnails: [MediaThumbnailInfo] = []
    
    switch embed {
    case .appBskyEmbedImagesView(let images):
      // Handle multiple images
      for image in images.images {
        if let thumbURL = URL(string: image.thumb.uriString()) {
          // Check if it's a GIF by looking at the original image URL
          let isGif = image.fullsize.uriString().lowercased().contains("gif") ||
                     image.thumb.uriString().lowercased().contains("gif")
          
          thumbnails.append(MediaThumbnailInfo(
            url: thumbURL,
            mediaType: isGif ? .gif : .image,
            totalCount: images.images.count
          ))
        }
      }
      
    case .appBskyEmbedGalleryView(let gallery):
      // Handle gallery images
      let galleryImages = gallery.items.compactMap { item -> AppBskyEmbedGallery.ViewImage? in
        if case .appBskyEmbedGalleryViewImage(let image) = item { return image } else { return nil }
      }
      for image in galleryImages {
        if let thumbURL = URL(string: image.thumbnail.uriString()) {
          thumbnails.append(MediaThumbnailInfo(
            url: thumbURL,
            mediaType: .image,
            totalCount: galleryImages.count
          ))
        }
      }

    case .appBskyEmbedVideoView(let video):
      // Handle video thumbnail
      if let thumbnailURI = video.thumbnail,
         let thumbURL = URL(string: thumbnailURI.uriString()) {
        thumbnails.append(MediaThumbnailInfo(
          url: thumbURL,
          mediaType: .video,
          totalCount: 1
        ))
      }
      
    case .appBskyEmbedExternalView(let external):
      // Handle external link thumbnail
      if let thumbURI = external.external.thumb,
         let thumbURL = URL(string: thumbURI.uriString()) {
        thumbnails.append(MediaThumbnailInfo(
          url: thumbURL,
          mediaType: .external,
          totalCount: 1
        ))
      }
      
    case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
      // Handle record with media - extract media part
      switch recordWithMedia.media {
      case .appBskyEmbedImagesView(let images):
        for image in images.images {
          if let thumbURL = URL(string: image.thumb.uriString()) {
            let isGif = image.fullsize.uriString().lowercased().contains("gif") ||
                       image.thumb.uriString().lowercased().contains("gif")
            
            thumbnails.append(MediaThumbnailInfo(
              url: thumbURL,
              mediaType: isGif ? .gif : .image,
              totalCount: images.images.count
            ))
          }
        }
        
      case .appBskyEmbedGalleryView(let gallery):
        let galleryImages = gallery.items.compactMap { item -> AppBskyEmbedGallery.ViewImage? in
          if case .appBskyEmbedGalleryViewImage(let image) = item { return image } else { return nil }
        }
        for image in galleryImages {
          if let thumbURL = URL(string: image.thumbnail.uriString()) {
            thumbnails.append(MediaThumbnailInfo(
              url: thumbURL,
              mediaType: .image,
              totalCount: galleryImages.count
            ))
          }
        }

      case .appBskyEmbedVideoView(let video):
        if let thumbnailURI = video.thumbnail,
           let thumbURL = URL(string: thumbnailURI.uriString()) {
          thumbnails.append(MediaThumbnailInfo(
            url: thumbURL,
            mediaType: .video,
            totalCount: 1
          ))
        }
        
      case .appBskyEmbedExternalView(let external):
        if let thumbURI = external.external.thumb,
           let thumbURL = URL(string: thumbURI.uriString()) {
          thumbnails.append(MediaThumbnailInfo(
            url: thumbURL,
            mediaType: .external,
            totalCount: 1
          ))
        }
        
      case .unexpected:
        break
      }
      
    case .appBskyEmbedRecordView:
      // Record embeds don't typically have media thumbnails
      break
      
    case .unexpected:
      break
}
    
    return thumbnails
  }
}

// MARK: - Supporting Views

struct NotificationIcon: View {
  let type: NotificationType

  var body: some View {
    Image(systemName: type.icon)
      .foregroundColor(type.color)
      .appFont(size: 28)
      .frame(width: 44, height: 44, alignment: .trailing)
      .contentShape(Rectangle())
  }
}

// MARK: - Media Thumbnail Support

struct MediaThumbnailInfo {
  let url: URL
  let mediaType: MediaType
  let totalCount: Int
  
  enum MediaType {
    case image
    case video
    case gif
    case external
    
    var placeholderIcon: String {
      switch self {
      case .image, .gif: return "photo.fill"
      case .video: return "play.rectangle.fill"
      case .external: return "link"
      }
    }
  }
}

struct NotificationMediaThumbnail: View {
  let thumbnails: [MediaThumbnailInfo]
  @Environment(AppState.self) private var appState: AppState
  
  private let thumbnailSize: CGFloat = 44
  private let cornerRadius: CGFloat = 8
  private let maxThumbnails = 3
  
  var body: some View {
    HStack(spacing: 6) {
      ForEach(0..<min(maxThumbnails, thumbnails.count), id: \.self) { index in
        let thumbnail = thumbnails[index]
        
        LazyImage(request: ImageLoadingManager.imageRequest(
          for: thumbnail.url,
          targetSize: CGSize(width: thumbnailSize * 2, height: thumbnailSize * 2)
        )) { state in
          if let image = state.image {
            image
              .resizable()
              .aspectRatio(contentMode: .fill)
          } else if state.error != nil {
            // Error state - show placeholder icon
            Image(systemName: thumbnail.mediaType.placeholderIcon)
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .background(Color.systemGray6)
          } else {
            // Loading state
            ProgressView()
              .scaleEffect(0.8)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .background(Color.systemGray6)
          }
        }
        .pipeline(ImageLoadingManager.shared.pipeline)
        .frame(width: thumbnailSize, height: thumbnailSize)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(
          // Add play icon for videos
          thumbnail.mediaType == .video ? 
          Image(systemName: "play.fill")
            .foregroundStyle(.white)
            .appFont(size: 12, weight: .bold)
            .shadow(radius: 2)
          : nil
        )
        .accessibilityLabel(accessibilityLabel(for: thumbnail))
      }
      
      // Show count indicator if there are more thumbnails
      if thumbnails.count > maxThumbnails {
        Text(verbatim: "+\((thumbnails.count - maxThumbnails).formatted())")
          .appFont(.customSystemFont(size: 12, weight: .medium, width: 60, relativeTo: .caption))
          .themedText(appState.themeManager, style: .secondary, appSettings: appState.appSettings)
          .frame(width: thumbnailSize, height: thumbnailSize)
          .background(Color.systemGray5)
          .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
      }
    }
  }
  
  private func accessibilityLabel(for thumbnail: MediaThumbnailInfo) -> LocalizedStringKey {
    switch thumbnail.mediaType {
    case .image: return "Image thumbnail"
    case .video: return "Video thumbnail"
    case .gif: return "GIF thumbnail"
    case .external: return "Link thumbnail"
    }
  }
}

/// A notification author's avatar. When the policy blurs it (`ui(.avatar)`:
/// `!warn`, `!hide` or an adult or graphic account label set to warn or hide)
/// the neutral placeholder is drawn and no image is requested.
struct NotificationAuthorAvatar: View {
  let author: AppBskyActorDefs.ProfileView
  let size: CGFloat
  @Environment(\.moderationPolicy) private var moderationPolicy
  @Environment(\.displayScale) private var displayScale

  var body: some View {
    if NotificationModeration.concealsAvatar(of: author, policy: moderationPolicy) {
      ModeratedAvatarPlaceholder(size: size)
    } else {
      let request = ImageRequestFactory.avatar(author.finalAvatarURL(), pointSize: size, scale: displayScale)
      LazyImage(request: request) { state in
        if let image = state.image {
          image
            .resizable()
            .scaledToFill()
        } else {
          Image(systemName: "person.crop.circle")
            .resizable()
            .scaledToFit()
            .foregroundStyle(.gray)
        }
      }
      .frame(width: size, height: size)
      .clipShape(Circle())
    }
  }
}

struct AvatarStack: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  #if os(iOS)
  @Environment(\.tabRootNavigationPath) private var tabRootNavigationPath
  #endif

  private var avatarNavigationPath: Binding<CatbirdNavigationPath> {
    #if os(iOS)
    tabRootNavigationPath ?? sceneContext.navigationManager.pathBinding(for: 2)
    #else
    sceneContext.navigationManager.pathBinding(for: 2)
    #endif
  }
  let notifications: [AppBskyNotificationListNotifications.Notification]
  var onInspectActors: (() -> Void)? = nil
  @Environment(AppState.self) private var appState: AppState
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let navigationPath = avatarNavigationPath

    HStack(spacing: 3) {
      ForEach(0..<min(3, notifications.count), id: \.self) { index in
        NotificationAuthorAvatar(author: notifications[index].author, size: 44)
        .onTapGesture {
          navigationPath.wrappedValue.append(
            NavigationDestination.profile(notifications[index].author.did.didString())
          )
        }
        .frame(width: 44, height: 44)
        .clipShape(Circle())
//        .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 1.5))
      }

      if notifications.count > 3 {
        let extraCount = notifications.count - 3
        if let onInspectActors {
          Button(action: onInspectActors) {
            overflowCountBadge(extraCount: extraCount)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(
            Text(
              "Show all \(notifications.count) people",
              comment: "Accessibility label for +N overflow pill in notification avatar stack"
            )
          )
        } else {
          overflowCountBadge(extraCount: extraCount)
        }
      }
    }
    .offset(x: -3)
  }

  private func overflowCountBadge(extraCount: Int) -> some View {
    Text(verbatim: "+\(extraCount.formatted())")
      .appFont(.customSystemFont(size: 16, weight: .medium, width: 60, relativeTo: .caption))
      .textScale(.secondary)
      .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
      .background(theme.surface(.elevated))
      .clipShape(Circle())
  }
}

/// Sheet listing all actors in a grouped notification (e.g. starter pack joins, custom feed likes,
/// likes/reposts) with profile navigation and inline follow actions.
private struct NotificationActorsSheet: View {
  let group: GroupedNotification
  let onSelectProfile: (String) -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  private var uniqueNotifications: [AppBskyNotificationListNotifications.Notification] {
    var seen = Set<String>()
    return group.notifications.filter { seen.insert($0.author.did.didString()).inserted }
  }

  private var sheetTitle: String {
    switch group.type {
    case .starterpackJoined:
      return String(localized: "Starter Pack Signups", comment: "Sheet title listing people who joined via a starter pack")
    case .feedgenLike:
      return String(localized: "Liked Your Feed", comment: "Sheet title listing people who liked a custom feed")
    case .like, .likeViaRepost:
      return String(localized: "Liked By", comment: "Sheet title listing people who liked a post")
    case .repost, .repostViaRepost:
      return String(localized: "Reposted By", comment: "Sheet title listing people who reposted a post")
    default:
      return String(localized: "People", comment: "Fallback sheet title listing actors in a grouped notification")
    }
  }

  var body: some View {
    NavigationStack {
      List {
        ForEach(uniqueNotifications, id: \.cid) { notification in
          FollowGroupFollowerRow(
            notification: notification,
            showsDivider: false,
            leadingIndent: Space.lg,
            onTap: {
              onSelectProfile(notification.author.did.didString())
            }
          )
          .listRowInsets(EdgeInsets())
        }
      }
      .listStyle(.plain)
      .background(theme.surface(.canvas))
      .navigationTitle(sheetTitle)
      .modifier(InlineTitleDisplayModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .catbirdSheetChrome(detents: [.medium, .large])
  }
}

private struct InlineTitleDisplayModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

#if DEBUG
#Preview("NotificationsView") {
  AsyncPreviewContent { appState in
    NotificationsView(appState: appState)
  }
}
#endif

private struct NotificationFeedPicker: View {
  @Binding var selection: NotificationsViewModel.NotificationFilter

  @Environment(\.catbirdTheme) private var theme
  @Namespace private var glassNamespace

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      filterTabsRow
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.xs)
    }
    .catbirdAnimation(.instant, value: selection)
  }

  @ViewBuilder
  private var filterTabsRow: some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      GlassEffectContainer(spacing: Space.sm) {
        tabsContent
      }
    } else {
      tabsContent
    }
  }

  private var tabsContent: some View {
    HStack(spacing: Space.sm) {
      ForEach(NotificationsViewModel.NotificationFilter.allCases, id: \.self) { feed in
        let isSelected = feed == selection
        Button {
          triggerSelectionHaptic()
          selection = feed
        } label: {
          filterPill(feed: feed, isSelected: isSelected)
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("notifications.feed.\(feed.rawValue)")
      }
    }
  }

  @ViewBuilder
  private func filterPill(feed: NotificationsViewModel.NotificationFilter, isSelected: Bool) -> some View {
    let label = Text(feed.title)
      .appFont(AppTextRole.footnote.weight(.semibold))
      .foregroundStyle(isSelected ? theme.onAccent : theme.text(.primary))
      .lineLimit(1)
      .padding(.horizontal, Space.md)
      .frame(minHeight: ControlHeight.sm)

    if isSelected {
      label.catbirdGlass(
        .prominent,
        in: Capsule(style: .continuous),
        interactive: true,
        tinted: true,
        glassEffectID: (id: "selected-notification-filter", namespace: glassNamespace)
      )
    } else {
      label.catbirdGlass(
        .regular,
        in: Capsule(style: .continuous),
        interactive: true
      )
    }
  }

  private func triggerSelectionHaptic() {
    #if os(iOS)
      PlatformHaptics.selection()
    #endif
  }
}
