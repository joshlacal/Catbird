import NukeUI
import OSLog
import Petrel
import SwiftData
import SwiftUI
import TipKit
import AuthenticationServices
#if os(iOS)
import UIKit
#endif
import UniformTypeIdentifiers
import Nuke

// MARK: - Feed Layout Mode

enum FeedsLayoutMode: String, CaseIterable {
  case grid
  case list

  var toggleSymbol: String {
    switch self {
    case .grid: return "list.bullet"
    case .list: return "square.grid.2x2"
    }
  }

  var accessibilityLabel: String {
    switch self {
    case .grid:
      return String(localized: "Switch to list view", comment: "Accessibility label for toggle switching feeds launchpad to list layout")
    case .list:
      return String(localized: "Switch to grid view", comment: "Accessibility label for toggle switching feeds launchpad to grid layout")
    }
  }
}

enum FeedsStartPageLayoutMetrics {
  static func iconSize(itemWidth: CGFloat) -> CGFloat {
    max(64, min(itemWidth * 0.8, 110))
  }

  static func bannerHeight(viewportSize: CGSize) -> CGFloat {
    let preferredHeight: CGFloat
    switch viewportSize.width {
    case ..<360: preferredHeight = 90
    case ..<480: preferredHeight = 108
    default: preferredHeight = 126
    }
    return ContainerLayoutMetrics.bannerHeight(
      viewportHeight: viewportSize.height,
      preferredHeight: preferredHeight
    )
  }

  static func columnCount(
    width: CGFloat,
    horizontalPadding: CGFloat,
    spacing: CGFloat,
    usesLargeText: Bool
  ) -> Int {
    guard width.isFinite, horizontalPadding.isFinite, spacing.isFinite else { return 1 }
    let minimumWidth: CGFloat = usesLargeText ? 130 : 88
    let usableWidth = max(0, width - horizontalPadding * 2)
    let safeSpacing = max(0, spacing)
    return max(1, min(4, Int((usableWidth + safeSpacing) / (minimumWidth + safeSpacing))))
  }
}

// MARK: - Feeds Drawer Preferences & Circles Policy

enum FeedsDrawerPreferences {
  static let showCirclesEntryKey = "feedsStartPage.showCirclesEntry"
  static let defaultShowCirclesEntry = true
  static let showDefaultFeedHeroKey = "feedsStartPage.showDefaultFeedHero"
  static let defaultShowDefaultFeedHero = true
}

enum FeedsDrawerCirclesLayout: Equatable, Sendable {
  /// Compact neutral Liquid Glass companion tile paired beside Default Feed.
  case companionTile
  /// Compact single-line 44pt capsule pill stacked below Default Feed for AX Dynamic Type or narrow drawers.
  case stackedCapsule
}

enum FeedsDrawerCirclesDisplayMode: Equatable, Sendable {
  /// Circles is unavailable/unoffered on this account, or hidden by user outside edit mode.
  case hidden
  /// Shows the redesigned Circles entry (paired companion tile or stacked compact capsule).
  case entry(FeedsDrawerCirclesLayout)
  /// Circles is available/offered, hidden by user, and edit mode is active:
  /// show a compact "Show Circles" glass recovery pill inside the drawer.
  case editModeRestorePill
}

enum FeedsDrawerCirclesPolicy {
  /// Minimum drawer width where Default Feed and the Circles companion tile sit side-by-side cleanly.
  static let sideBySideMinimumWidth: CGFloat = 320
  /// Fixed compact width for the neutral Circles companion tile (within 76–84pt on the 4pt grid).
  static let companionTileWidth: CGFloat = 80

  /// Returns `true` when Circles should stack below Default Feed as a compact capsule pill.
  static func usesStackedLayout(
    isAccessibilityDynamicType: Bool,
    drawerWidth: CGFloat
  ) -> Bool {
    if isAccessibilityDynamicType { return true }
    guard drawerWidth.isFinite, drawerWidth > 0 else { return false }
    return drawerWidth < sideBySideMinimumWidth
  }

  /// Resolves what Circles UI (if any) should render in the Feeds drawer.
  static func displayMode(
    isCirclesAvailable: Bool,
    showCirclesEntry: Bool,
    isEditingFeeds: Bool,
    isAccessibilityDynamicType: Bool,
    drawerWidth: CGFloat
  ) -> FeedsDrawerCirclesDisplayMode {
    guard isCirclesAvailable else { return .hidden }
    if showCirclesEntry {
      let layout: FeedsDrawerCirclesLayout = usesStackedLayout(
        isAccessibilityDynamicType: isAccessibilityDynamicType,
        drawerWidth: drawerWidth
      ) ? .stackedCapsule : .companionTile
      return .entry(layout)
    }
    return isEditingFeeds ? .editModeRestorePill : .hidden
  }

  /// Returns whether Settings → Feed Library should show the "Show Circles in Feeds Menu" toggle.
  static func showsSettingsToggle(isCirclesAvailable: Bool) -> Bool {
    isCirclesAvailable
  }
}

// MARK: - FeedsStartPage
struct FeedsStartPage: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  // Environment and State properties
  @Environment(AppState.self) private var appState
  @Environment(\.modelContext) private var modelContext
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @Environment(\.displayScale) private var displayScale

  private var reduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.containerViewportSize) private var parentViewportSize
  @State private var measuredContainerSize = CGSize.zero
  /// True once the banner has scrolled up under the drawer's top bar, when the
  /// rows beneath it need the system scroll-edge fade.
  @State private var hasScrolledPastBanner = false
  #if os(iOS)
  @Environment(\.inSideDrawer) private var inSideDrawer
  #else
  private var inSideDrawer: Bool { false }
  #endif
  @AppStorage("feedsStartPage.layoutMode") private var layoutModeRaw: String = FeedsLayoutMode.grid.rawValue
  @AppStorage(FeedsDrawerPreferences.showCirclesEntryKey)
  private var showCirclesEntry: Bool = FeedsDrawerPreferences.defaultShowCirclesEntry

  @AppStorage(FeedsDrawerPreferences.showDefaultFeedHeroKey)
  private var showDefaultFeedHero: Bool = FeedsDrawerPreferences.defaultShowDefaultFeedHero
  private var layoutMode: FeedsLayoutMode {
    FeedsLayoutMode(rawValue: layoutModeRaw) ?? .grid
  }
  @State private var isEditingFeeds = false
  @Binding var isDrawerOpen: Bool
  @State private var viewModel: FeedsStartPageViewModel?
  @Binding var selectedFeed: FetchType
  @Binding var currentFeedName: String

  // State invalidation subscription
  @State private var stateInvalidationSubscriber: FeedsStartPageStateSubscriber?

  // UI State
  @State private var searchText = ""
  @State private var isSearchBarVisible = false
  @FocusState private var isFeedSearchFocused: Bool
  @State private var isLoaded = false
  @State private var isInitialized = false
  @State private var currentUserDID: String?  // Track current account for change detection
  @State private var showAddFeedSheet = false
  @State private var discoveryInitialQuery = ""
  @State private var newFeedURI = ""
  @State private var pinNewFeed = false
  @State private var showProtectedSystemFeedAlert = false
  @State private var lastProtectedFeedAction: String = ""
  @State private var showErrorAlert = false
  @State private var isEnablingCircles = false
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var errorAlertMessage = ""
  @State private var pendingFeedRemoval: PendingFeedRemoval?
  @State private var isEmptyPinnedDropTarget = false
  // Preview state
  

  // Drag and drop state
  @State private var draggedFeedItem: String?
  @State private var isDragging: Bool = false
  @State private var draggedItemCategory: String?
  @State private var dropTargetItem: String?
  @State private var isDefaultFeedDropTarget = false
  @Namespace private var glassNamespace
  @Namespace private var defaultFeedGlassNamespace

  // Profile state
  @State private var profile: AppBskyActorDefs.ProfileViewDetailed?
  @State private var isLoadingProfile = false
  @State private var isShowingAccountSwitcher = false

  // Feeds state
  @State private var filteredPinnedFeeds: [String] = []
  @State private var filteredSavedFeeds: [String] = []
  @State private var defaultFeed: String?
  @State private var defaultFeedName: String = "Timeline"

  // Logging
  private let logger = Logger(subsystem: "blue.catbird", category: "FeedsStartPage")

  private var drawerPrimaryTextColor: Color {
    .primary
  }

  private var drawerSecondaryTextColor: Color {
    .secondary
  }

  private var drawerTertiaryTextColor: Color {
    .secondary
  }

  // MARK: - Layout Calculations
  // The artwork is deliberately compact; account identity has its own row below.
  private var bannerHeight: CGFloat {
    FeedsStartPageLayoutMetrics.bannerHeight(viewportSize: viewportSize)
  }

  // Responsive avatar size
  private var avatarSize: CGFloat {
    isNarrowDrawer ? 54 : 64
  }

  // Sizing properties
  private var viewportSize: CGSize { parentViewportSize ?? measuredContainerSize }
  private var drawerWidth: CGFloat {
    viewportSize.width
  }
  // Single threshold for the narrow (phone-width) vs. wide (iPad/Mac) drawer.
  private var isNarrowDrawer: Bool { drawerWidth < 360 }
  // Single source of truth for drawer card corner rounding (HIG: consistent shapes).
  private let cardCornerRadius: Radius = .md
  // Concentric with the 12pt icon inside `FeedsGridFeedLabel`'s padding.
  private let gridCellCornerRadius: Radius = .lg
  private var gridSpacing: CGFloat {
    isNarrowDrawer ? Space.sm : Space.md
  }
  private var horizontalPadding: CGFloat {
    isNarrowDrawer ? Space.md : Space.xl
  }
  private var columns: Int {
    FeedsStartPageLayoutMetrics.columnCount(
      width: drawerWidth,
      horizontalPadding: horizontalPadding,
      spacing: gridSpacing,
      usesLargeText: dynamicTypeSize.isAccessibilitySize
    )
  }
  private var itemWidth: CGFloat {
    let availableWidth = drawerWidth - (horizontalPadding * 2) - (gridSpacing * CGFloat(columns - 1))
    return max(1, min(availableWidth / CGFloat(columns), 140))
  }
  private var iconSize: CGFloat {
    FeedsStartPageLayoutMetrics.iconSize(itemWidth: itemWidth)
  }

  // MARK: - Initialization
  init(
    appState: AppState,
    selectedFeed: Binding<FetchType>,
    currentFeedName: Binding<String>,
    isDrawerOpen: Binding<Bool>
  ) {
    self._selectedFeed = selectedFeed
    self._currentFeedName = currentFeedName
    self._isDrawerOpen = isDrawerOpen
    self._viewModel = State(initialValue: nil)
  }

  // MARK: - Helper Methods
  private var selectedFeedURIString: String? {
    switch selectedFeed {
    case .feed(let uri), .list(let uri):
      return uri.uriString()
    default:
      return nil
    }
  }

  private func isSelected(uri: ATProtocolURI? = nil, feedURI: String) -> Bool {
    if SystemFeedTypes.isTimelineFeed(feedURI) {
      return selectedFeed == .timeline
    }
    if let uri {
      return selectedFeedURIString == uri.uriString()
    }
    return selectedFeedURIString == feedURI
  }

  private func isDefaultFeedSelected() -> Bool {
    guard let defaultFeed = defaultFeed else { return selectedFeed == .timeline }
    return isSelected(feedURI: defaultFeed)
  }

  private func loadUserProfile() async {
    guard let client = appState.atProtoClient else { return }

    isLoadingProfile = true

    do {
      // Get the DID first
      let did: String = appState.userDID

      // Fetch the profile
      let (responseCode, profileData) = try await client.app.bsky.actor.getProfile(
        input: .init(actor: ATIdentifier(string: did))
      )

      // Drop a response that arrives after the account changed.
      if responseCode == 200, let profileData = profileData,
         profileData.did.description == appState.userDID {
        profile = profileData
      }
    } catch {
      logger.error("Failed to load user profile: \(error)")
    }

    isLoadingProfile = false
  }

  @MainActor
  private func refreshFeedLists() async {
    guard let viewModel else { return }
    await viewModel.updateCaches()
    applyFilter(using: viewModel)
  }

  @MainActor
  private func applySearchFilter() {
    guard let viewModel else { return }
    applyFilter(using: viewModel)
  }

  @MainActor
  private func applyFilter(using viewModel: FeedsStartPageViewModel) {
    let pinnedFeeds = viewModel.cachedPinnedFeeds
    let savedFeeds = viewModel.cachedSavedFeeds

    defaultFeed = pinnedFeeds.first
    if let feed = defaultFeed,
      let uri = try? ATProtocolURI(uriString: feed)
    {
      defaultFeedName = viewModel.displayName(for: uri)
    } else {
      defaultFeedName = "Timeline"
    }

    let pinnedSet = Set(pinnedFeeds)
    if searchText.isEmpty {
      filteredPinnedFeeds = pinnedFeeds
      filteredSavedFeeds = savedFeeds.filter { !pinnedSet.contains($0) }
    } else {
      filteredPinnedFeeds = viewModel.filteredFeeds(pinnedFeeds, searchText: searchText)
      let filteredSaved = viewModel.filteredFeeds(savedFeeds, searchText: searchText)
      filteredSavedFeeds = filteredSaved.filter { !pinnedSet.contains($0) }
    }
  }

  @MainActor
  private func updateFilteredFeeds() async {
    await refreshFeedLists()
  }

  private func resetDragState() {
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      dropTargetItem = nil
      draggedFeedItem = nil
      isDragging = false
      draggedItemCategory = nil
      isDefaultFeedDropTarget = false
    }
  }

  // Build a Nuke ImageRequest that decodes at the exact pixel size for avatars
  private func avatarImageRequest(from urlString: String?, sizeInPoints: CGFloat) -> ImageRequest? {
    guard let urlString, let url = URL(string: urlString) else { return nil }
    let pixelSize = CGSize(width: sizeInPoints * displayScale, height: sizeInPoints * displayScale)
    let processors: [any ImageProcessing] = [
      ImageProcessors.Resize(size: pixelSize, unit: .pixels, contentMode: .aspectFill)
    ]
    return ImageRequest(url: url, processors: processors, priority: .high)
  }

  // MARK: - UI Components
  /// Expands a control's hit area to Apple's 44×44pt minimum (HIG: Controls).
  private func hitTarget44<V: View>(_ content: V) -> some View {
    content
      .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
  }

  @ViewBuilder
  private func sectionHeader(title: LocalizedStringKey, systemImage: String) -> some View {
    HStack(spacing: Space.sm) {
      Image(systemName: systemImage)
        .accessibilityHidden(true)
      Text(title)
      Spacer()
    }
    .appFont(AppTextRole.headline)
    .foregroundStyle(drawerSecondaryTextColor)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.top, Space.lg)
    .padding(.bottom, Space.md)
  }

  @ViewBuilder
  private func addFeedButton() -> some View {
    Button {
      discoveryInitialQuery = ""
      showAddFeedSheet = true
    } label: {
      hitTarget44(
        Image(systemName: "plus")
          .appFont(size: 16)
          .foregroundStyle(Color.accentColor)
      )
      .modifier(LaunchpadGlassCircle(isEnabled: inSideDrawer))
    }
    .accessibilityLabel("Add Feed")
    .accessibilityHint("Discover and add a feed")
  }

  @ViewBuilder
  private func defaultFeedReorderTarget(matchesCompanionHeight: Bool) -> some View {
    if let defaultFeed {
      ForEach([defaultFeed], id: \.self) { _ in
        // iOS 27 SwiftUI traps on drag lift ("Unexpected identifier type") when a
        // reorderable item's root is conditional content; ZStack pins a single root.
        ZStack {
          bigDefaultFeedButton(matchesCompanionHeight: matchesCompanionHeight)
        }
      }
      .feedReorderable(collectionID: "default")
    } else {
      bigDefaultFeedButton(matchesCompanionHeight: matchesCompanionHeight)
    }
  }

  @ViewBuilder
  private func bigDefaultFeedButton(matchesCompanionHeight: Bool) -> some View {
    let selected = isDefaultFeedSelected()
    return Button {
      guard !isEditingFeeds else { return }

      #if os(iOS)
      PlatformHaptics.rigid()
      #endif

      if let feedURI = defaultFeed, SystemFeedTypes.isTimelineFeed(feedURI) {
        selectedFeed = .timeline
        currentFeedName = "Timeline"
      } else if let feedURI = defaultFeed, let uri = try? ATProtocolURI(uriString: feedURI) {
        let uriString = uri.uriString()
        if uriString.contains("/app.bsky.graph.list/") {
          selectedFeed = .list(uri)
        } else {
          selectedFeed = .feed(uri)
        }
        currentFeedName = defaultFeedName
      } else {
        selectedFeed = .timeline
        currentFeedName = "Timeline"
      }

      isDrawerOpen = false
    } label: {
      HStack(spacing: Space.md) {
        FeedsDefaultFeedLabel(
          name: defaultFeedName,
          isSelected: selected
        ) {
          defaultFeedIcon(iconSize: AvatarSize.lg)
        }
        .padding(Space.md)
        .frame(maxWidth: .infinity, maxHeight: matchesCompanionHeight ? .infinity : nil)
        .background {
          if !inSideDrawer {
            Radius.xl.shape
              .fill(catbirdTheme.surface(.elevated))
              .overlay(
                selectionBackground(
                  isSelected: selected,
                  isDropTarget: isDefaultFeedDropTarget,
                  radius: .xl
                )
              )
          }
        }
        .modifier(LaunchpadGlassChip(
          radius: .xl,
          isEnabled: inSideDrawer && !selected
        ))
        .modifier(LaunchpadSelectionGlass(
          isSelected: selected,
          isDropTarget: false,
          radius: .xl,
          namespace: defaultFeedGlassNamespace,
          isEnabled: inSideDrawer
        ))
        .overlay {
          if inSideDrawer && isDefaultFeedDropTarget {
            Radius.xl.shape
              .strokeBorder(catbirdTheme.accentChrome, lineWidth: 2)
          } else if inSideDrawer && selected {
            Radius.xl.shape
              .strokeBorder(
                catbirdTheme.accentChrome,
                lineWidth: catbirdTheme.isHighContrast ? 2 : 1.5
              )
          }
        }
        .contentShape(Radius.xl.shape)
      }
      .frame(maxWidth: .infinity, maxHeight: matchesCompanionHeight ? .infinity : nil)
    }
    .buttonStyle(PlainButtonStyle())
    .contextMenu {
      if let defaultFeed {
        feedContextMenu(
          feedURI: defaultFeed,
          title: defaultFeedName,
          category: "default",
          uri: SystemFeedTypes.isTimelineFeed(defaultFeed) ? nil : (try? ATProtocolURI(uriString: defaultFeed))
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: matchesCompanionHeight ? .infinity : nil)
    .feedLegacyDragAndDrop { content in
      if let vm = viewModel {
        content
        .onDrop(
          of: [UTType.plainText.identifier],
          delegate: DefaultFeedDropDelegate(
            viewModel: vm,
            draggedItem: $draggedFeedItem,
            isDragging: $isDragging,
            draggedItemCategory: $draggedItemCategory,
            dropTargetItem: $dropTargetItem,
            selectedFeed: $selectedFeed,
            currentFeedName: $currentFeedName,
            isDefaultFeedDropTarget: $isDefaultFeedDropTarget,
            defaultFeed: $defaultFeed,
            defaultFeedName: $defaultFeedName,
            resetDragState: resetDragState
          )
        )
      } else {
        content
      }
    }
    .accessibility(label: Text("Open \(defaultFeedName) feed"))
    .accessibility(hint: Text("Your default feed. Double tap to open it and close the menu"))
    .accessibilityValue(selected ? "Selected" : "")
    .accessibilityAddTraits(.isButton)
  }

  @ViewBuilder
  private func defaultFeedAndCirclesHero(contentWidth: CGFloat) -> some View {
    let effectiveWidth = contentWidth > 0 ? contentWidth : drawerWidth
    let displayMode = FeedsDrawerCirclesPolicy.displayMode(
      isCirclesAvailable: appState.circlesOffered,
      showCirclesEntry: showCirclesEntry,
      isEditingFeeds: isEditingFeeds,
      isAccessibilityDynamicType: dynamicTypeSize.isAccessibilitySize,
      drawerWidth: effectiveWidth
    )
    FeedsDefaultAndCirclesRow(
      displayMode: displayMode,
      isEditingFeeds: isEditingFeeds,
      isCirclesEnabled: appState.circlesEnabled,
      isEnablingCircles: isEnablingCircles,
      onOpenCircles: handleCirclesEntryTap,
      onHideCircles: hideCirclesEntry,
      onRestoreCircles: restoreCirclesEntry
    ) {
      defaultFeedReorderTarget(matchesCompanionHeight: displayMode == .entry(.companionTile))
    }
  }

  private func handleCirclesEntryTap() {
    guard !isEditingFeeds, !isEnablingCircles else { return }
    #if os(iOS)
    PlatformHaptics.rigid()
    #endif
    if appState.circlesEnabled {
      openCirclesFeed()
    } else {
      Task { await enableCirclesThenOpen() }
    }
  }

  private func hideCirclesEntry() {
    #if os(iOS)
    PlatformHaptics.rigid()
    #endif
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      showCirclesEntry = false
    }
  }

  private func restoreCirclesEntry() {
    #if os(iOS)
    PlatformHaptics.rigid()
    #endif
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      showCirclesEntry = true
    }
  }

  private func openCirclesFeed() {
    sceneContext.navigationManager.navigate(to: .circlesFeed)
    isDrawerOpen = false
  }

  /// This account never granted the Circle Spaces permission: ask for it, then open Circles.
  @MainActor
  private func enableCirclesThenOpen() async {
    isEnablingCircles = true
    defer { isEnablingCircles = false }
    do {
      let outcome = try await CircleEnablement.enable(appState: appState, using: webAuthenticationSession)
      if outcome == .enabled {
        openCirclesFeed()
      } else if let message = CircleEnablement.message(for: outcome) {
        errorAlertMessage = message
        showErrorAlert = true
      }
    } catch {
      Logger(subsystem: "blue.catbird", category: "FeedsStartPage")
        .error("Failed to enable Circles from FeedsStartPage: \(error.localizedDescription, privacy: .public)")
      if let message = (error as? CircleError)?.userFacingMessage(
        action: String(localized: "turn on Circles", comment: "Action phrase when enabling Circles fails")
      ) ?? UserFacingError.message(
        for: error,
        action: String(localized: "turn on Circles", comment: "Action phrase when enabling Circles fails")
      ) {
        errorAlertMessage = message
        showErrorAlert = true
      }
    }
  }

  @ViewBuilder
  private func defaultFeedIcon(iconSize: CGFloat) -> some View {
    Group {
      if let feedURI = defaultFeed,
        !SystemFeedTypes.isTimelineFeed(feedURI),
        let uri = try? ATProtocolURI(uriString: feedURI)
      {
        if uri.uriString().contains("/app.bsky.graph.list/"),
           let list = viewModel?.listDetails[uri] {
          // List avatar
          LazyImage(
            request: avatarImageRequest(from: list.avatar?.uriString(), sizeInPoints: iconSize)
          ) { state in
            if let image = state.image {
              image
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: iconSize, height: iconSize)
                .catbirdClip(.md)
            } else {
              feedPlaceholder(for: list.name)
                .frame(width: iconSize, height: iconSize)
                .catbirdClip(.md)
            }
          }
        } else if let generator = viewModel?.feedGenerators[uri] {
          // Custom feed avatar
          LazyImage(
            request: avatarImageRequest(from: generator.avatar?.uriString(), sizeInPoints: iconSize)
          ) { state in
            if let image = state.image {
              image
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: iconSize, height: iconSize)
                .catbirdClip(.md)
            } else {
              feedPlaceholder(for: defaultFeedName)
                .frame(width: iconSize, height: iconSize)
                .catbirdClip(.md)
            }
          }
        } else {
          feedPlaceholder(for: defaultFeedName)
            .frame(width: iconSize, height: iconSize)
            .catbirdClip(.md)
        }
      } else {
        CatbirdSymbolTile.timeline()
          .frame(width: iconSize, height: iconSize)
      }
    }
    .frame(width: iconSize, height: iconSize)
    .catbirdClip(.md)
  }

  @ViewBuilder
  private func gridSection(for feeds: [String], category: String) -> some View {
    if layoutMode == .list {
      listSection(for: feeds, category: category)
    } else {
      gridLayoutSection(for: feeds, category: category)
    }
  }

  /// Feeds to render in a category's grid/list section, excluding whichever
  /// one is already shown in the big default-feed button. Only the "pinned"
  /// category can contain the default feed (it's always `pinnedFeeds.first`,
  /// see `updateFilteredFeeds`) — "saved" never does, so it must show every
  /// matching feed including its first. Filters by identity (the exact
  /// `defaultFeed` URI) rather than dropping whatever's positionally first:
  /// under an active search filter, the positionally-first *matching* pinned
  /// feed isn't necessarily the (search-agnostic) default feed, so a
  /// positional drop could either hide an unrelated matching feed or, if the
  /// default feed itself is what's left first, fail to exclude it — both
  /// wrong. Filtering by identity keeps this correct regardless of search.
  private func displayFeeds(_ feeds: [String], category: String) -> [String] {
    guard showDefaultFeedHero, category == "pinned" else { return feeds }
    return feeds.filter { $0 != defaultFeed }
  }

  @ViewBuilder
  private func gridLayoutSection(for feeds: [String], category: String) -> some View {
    LazyVGrid(
      columns: Array(
        repeating: GridItem(.flexible(), spacing: gridSpacing, alignment: .top),
        count: columns
      ),
      spacing: gridSpacing
    ) {
      ForEach(displayFeeds(feeds, category: category), id: \.self) { feed in
        // Single non-conditional root per reorderable item; see defaultFeedReorderTarget.
        ZStack {
          if SystemFeedTypes.isTimelineFeed(feed) {
            timelineFeedLink(feedURI: feed, category: category)
          } else if let uri = try? ATProtocolURI(uriString: feed) {
            feedLink(for: uri, feedURI: feed, category: category)
          }
        }
      }
      .feedReorderable(collectionID: category)
    }
    .catbirdAnimation(Motion.enter, value: feeds)
    .padding(.bottom, Space.sm)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(
      category == "pinned"
        ? Text("Pinned feeds grid", comment: "Accessibility label for the pinned feeds grid section")
        : Text("Saved feeds grid", comment: "Accessibility label for the saved feeds grid section")
    )
  }

  @ViewBuilder
  private func listSection(for feeds: [String], category: String) -> some View {
    VStack(spacing: Space.xs) {
      ForEach(displayFeeds(feeds, category: category), id: \.self) { feed in
        // Single non-conditional root per reorderable item; see defaultFeedReorderTarget.
        ZStack {
          if SystemFeedTypes.isTimelineFeed(feed) {
            listRow(
              feedURI: feed,
              category: category,
              title: String(localized: "Timeline", comment: "Display name for the home chronological timeline feed"),
              iconView: AnyView(timelineListIcon())
            )
          } else if let uri = try? ATProtocolURI(uriString: feed) {
            let title = viewModel?.displayName(for: uri) ?? String(localized: "Feed", comment: "Fallback display name for a custom feed")
            let subtitle: String? = {
              if uri.uriString().contains("/app.bsky.graph.list/") {
                return viewModel?.listDetails[uri]?.description
              }
              return viewModel?.feedGenerators[uri]?.description
            }()
            listRow(
              feedURI: feed,
              category: category,
              title: title,
              subtitle: subtitle,
              iconView: AnyView(feedListIcon(for: uri)),
              uri: uri
            )
          }
        }
      }
      .feedReorderable(collectionID: category)
    }
    .catbirdAnimation(Motion.enter, value: feeds)
    .padding(.bottom, Space.sm)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(
      category == "pinned"
        ? Text("Pinned feeds list", comment: "Accessibility label for the pinned feeds list section")
        : Text("Saved feeds list", comment: "Accessibility label for the saved feeds list section")
    )
  }

  private static let listRowIconSize: CGFloat = AvatarSize.md

  @ViewBuilder
  private func timelineListIcon() -> some View {
    CatbirdSymbolTile.timeline(radius: .sm)
      .frame(width: Self.listRowIconSize, height: Self.listRowIconSize)
  }

  @ViewBuilder
  private func feedListIcon(for uri: ATProtocolURI) -> some View {
    Group {
      if uri.uriString().contains("/app.bsky.graph.list/"), let list = viewModel?.listDetails[uri] {
        LazyImage(
          request: avatarImageRequest(from: list.avatar?.uriString(), sizeInPoints: Self.listRowIconSize)
        ) { state in
          if let image = state.image {
            image.resizable().aspectRatio(contentMode: .fill)
          } else {
            feedPlaceholder(for: list.name)
          }
        }
      } else if let generator = viewModel?.feedGenerators[uri] {
        LazyImage(
          request: avatarImageRequest(from: generator.avatar?.uriString(), sizeInPoints: Self.listRowIconSize)
        ) { state in
          if let image = state.image {
            image.resizable().aspectRatio(contentMode: .fill)
          } else {
            feedPlaceholder(for: generator.displayName)
          }
        }
      } else {
        feedPlaceholder(for: viewModel?.extractTitle(from: uri) ?? "")
      }
    }
    .frame(width: Self.listRowIconSize, height: Self.listRowIconSize)
    .catbirdClip(.sm)
  }

  private func listRow(
    feedURI: String,
    category: String,
    title: String,
    subtitle: String? = nil,
    iconView: AnyView,
    uri: ATProtocolURI? = nil
  ) -> some View {
    let selected = isSelected(uri: uri, feedURI: feedURI)
    return Button {
      guard !isEditingFeeds else { return }
      #if os(iOS)
      PlatformHaptics.rigid()
      #endif

      if SystemFeedTypes.isTimelineFeed(feedURI) {
        selectedFeed = .timeline
        currentFeedName = "Timeline"
      } else if let uri = try? ATProtocolURI(uriString: feedURI) {
        let uriString = uri.uriString()
        if uriString.contains("/app.bsky.graph.list/") {
          selectedFeed = .list(uri)
        } else {
          selectedFeed = .feed(uri)
        }
        currentFeedName = title
      }
      isDrawerOpen = false
    } label: {
      HStack(spacing: Space.md) {
        iconView

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(title)
            .appFont(AppTextRole.body)
            .foregroundStyle(drawerPrimaryTextColor)
            .lineLimit(1)
            .truncationMode(.tail)
          if let subtitle, !subtitle.isEmpty {
            Text(subtitle)
              .appFont(AppTextRole.caption)
              .foregroundStyle(drawerSecondaryTextColor)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if isEditingFeeds {
          if !SystemFeedTypes.isTimelineFeed(feedURI) {
            Button {
              pendingFeedRemoval = PendingFeedRemoval(uri: feedURI, title: title)
            } label: {
              hitTarget44(
                Image(systemName: "minus.circle.fill")
                  .appFont(size: 20)
                  .foregroundStyle(catbirdTheme.semantic(.danger))
              )
            }
            .buttonStyle(PlainButtonStyle())
            .accessibilityLabel("Remove feed")
          }
        } else {
          Image(systemName: selected ? "checkmark.circle.fill" : "chevron.forward")
            .appFont(AppTextRole.caption)
            .foregroundStyle(selected ? Color.accentColor : drawerTertiaryTextColor)
            .accessibilityHidden(true)
        }
      }
      .padding(.vertical, Space.sm)
      .padding(.horizontal, Space.md)
      .background(
        selectionBackground(
          isSelected: selected,
          isDropTarget: dropTargetItem == feedURI
        )
      )
      .contentShape(.dragPreview, Radius.md.shape)
      .contentShape(Rectangle())
    }
    .buttonStyle(PlainButtonStyle())
    .contextMenu {
      feedContextMenu(feedURI: feedURI, title: title, category: category, uri: uri)
    }
    .feedLegacyDragAndDrop { content in
      if let vm = viewModel {
        content
        .onDrag {
          draggedFeedItem = feedURI
          isDragging = true
          draggedItemCategory = category
          return NSItemProvider(object: feedURI as NSString)
        }
        .onDrop(
          of: [UTType.plainText.identifier],
          delegate: FeedDropDelegate(
            item: feedURI,
            items: category == "pinned" ? (vm.cachedPinnedFeeds) : (vm.cachedSavedFeeds),
            category: category,
            viewModel: vm,
            draggedItem: $draggedFeedItem,
            isDragging: $isDragging,
            draggedItemCategory: $draggedItemCategory,
            dropTargetItem: $dropTargetItem,
            resetDragState: resetDragState,
            appSettings: appState.appSettings
          )
        )
      } else {
        content
      }
    }
    .opacity(draggedFeedItem == feedURI && isDragging ? 0.4 : 1.0)
    .accessibility(label: Text(title))
    .accessibilityValue(selected ? "Selected" : "")
    .accessibility(hint: Text(isEditingFeeds ? "Editing — tap minus to remove" : "Double tap to open this feed"))
    .accessibilityAddTraits(.isButton)
  }

  @ViewBuilder
  private func feedLink(for uri: ATProtocolURI, feedURI: String, category: String) -> some View {
    let selected = isSelected(uri: uri, feedURI: feedURI)
    let displayName = viewModel?.displayName(for: uri) ?? "Feed"
    return Button {
      guard !isEditingFeeds else { return }

      #if os(iOS)
      PlatformHaptics.rigid()
      #endif

      // Choose correct fetch type based on URI collection
      let uriString = uri.uriString()
      if uriString.contains("/app.bsky.graph.list/") {
        selectedFeed = .list(uri)
      } else {
        selectedFeed = .feed(uri)
      }
      currentFeedName = displayName
      isDrawerOpen = false
    } label: {
      FeedsGridFeedLabel(
        title: displayName,
        isSelected: selected,
        iconSize: iconSize,
        itemWidth: itemWidth
      ) {
        // Feed icon
        Group {
          if uri.uriString().contains("/app.bsky.graph.list/"), let list = viewModel?.listDetails[uri] {
            LazyImage(
              request: avatarImageRequest(from: list.avatar?.uriString(), sizeInPoints: iconSize)
            ) { state in
              if let image = state.image {
                image.resizable().aspectRatio(contentMode: .fill)
              } else {
                feedPlaceholder(for: list.name)
              }
            }
          } else if let generator = viewModel?.feedGenerators[uri] {
            LazyImage(
              request: avatarImageRequest(from: generator.avatar?.uriString(), sizeInPoints: iconSize)
            ) { state in
              if let image = state.image {
                image.resizable().aspectRatio(contentMode: .fill)
              } else {
                feedPlaceholder(for: generator.displayName)
              }
            }
          } else {
            feedPlaceholder(for: viewModel?.extractTitle(from: uri) ?? "")
          }
        }
      }
      .background(
        Group {
          if !inSideDrawer {
            selectionBackground(
              isSelected: selected,
              isDropTarget: dropTargetItem == feedURI
            )
          }
        }
      )
      .modifier(
        LaunchpadSelectionGlass(
          isSelected: selected,
          isDropTarget: dropTargetItem == feedURI,
          radius: gridCellCornerRadius,
          namespace: glassNamespace,
          isEnabled: inSideDrawer
        )
      )
      .contentShape(.dragPreview, gridCellCornerRadius.shape)

    }
    .buttonStyle(PlainButtonStyle())
    .contextMenu {
      feedContextMenu(feedURI: feedURI, title: displayName, category: category, uri: uri)
    }
    .modifier(FeedRemovalBadgeOverlay(
      isEditing: isEditingFeeds,
      iconSize: iconSize,
      iconTopInset: 6,
      action: { pendingFeedRemoval = PendingFeedRemoval(uri: feedURI, title: displayName) }
    ))
    .feedLegacyDragAndDrop { content in
      if let vm = viewModel {
        content
        .onDrag {
          draggedFeedItem = feedURI
          isDragging = true
          draggedItemCategory = category
          return NSItemProvider(object: feedURI as NSString)
        }
        .onDrop(
          of: [UTType.plainText.identifier],
          delegate: FeedDropDelegate(
            item: feedURI,
            items: category == "pinned" ? vm.cachedPinnedFeeds : vm.cachedSavedFeeds,
            category: category,
            viewModel: vm,
            draggedItem: $draggedFeedItem,
            isDragging: $isDragging,
            draggedItemCategory: $draggedItemCategory,
            dropTargetItem: $dropTargetItem,
            resetDragState: resetDragState,
            appSettings: appState.appSettings
          )
        )
      } else {
        content
      }
    }
    .accessibility(
      label: Text(displayName)
    )
    .accessibilityValue(selected ? "Selected" : "")
    .accessibility(hint: Text("Double tap to open this feed"))
    .accessibilityAddTraits(.isButton)
  }

  private func timelineFeedLink(feedURI: String, category: String) -> some View {
    let selected = (selectedFeed == .timeline)
    return Button {
      guard !isEditingFeeds else { return }

      #if os(iOS)
      PlatformHaptics.rigid()
      #endif

      selectedFeed = .timeline
      currentFeedName = "Timeline"
      isDrawerOpen = false
    } label: {
      FeedsGridFeedLabel(
        title: String(localized: "Timeline", comment: "Display name for the home chronological timeline feed"),
        isSelected: selected,
        iconSize: iconSize,
        itemWidth: itemWidth
      ) {
        CatbirdSymbolTile.timeline()
      }
      .background(
        Group {
          if !inSideDrawer {
            selectionBackground(
              isSelected: selected,
              isDropTarget: dropTargetItem == feedURI
            )
          }
        }
      )
      .modifier(
        LaunchpadSelectionGlass(
          isSelected: selected,
          isDropTarget: dropTargetItem == feedURI,
          radius: gridCellCornerRadius,
          namespace: glassNamespace,
          isEnabled: inSideDrawer
        )
      )
      .contentShape(.dragPreview, gridCellCornerRadius.shape)
    }
    .buttonStyle(PlainButtonStyle())
    .contextMenu {
      feedContextMenu(
        feedURI: feedURI,
        title: String(localized: "Timeline", comment: "Display name for the home chronological timeline feed"),
        category: category,
        uri: nil
      )
    }
    .feedLegacyDragAndDrop { content in
      if let vm = viewModel {
        content
        .onDrag {
          draggedFeedItem = feedURI
          isDragging = true
          draggedItemCategory = category
          return NSItemProvider(object: feedURI as NSString)
        }
        .onDrop(
          of: [UTType.plainText.identifier],
          delegate: FeedDropDelegate(
            item: feedURI,
            items: category == "pinned" ? vm.cachedPinnedFeeds : vm.cachedSavedFeeds,
            category: category,
            viewModel: vm,
            draggedItem: $draggedFeedItem,
            isDragging: $isDragging,
            draggedItemCategory: $draggedItemCategory,
            dropTargetItem: $dropTargetItem,
            resetDragState: resetDragState,
            appSettings: appState.appSettings
          )
        )
      } else {
        content
      }
    }
    .opacity(draggedFeedItem == feedURI && isDragging ? 0.4 : 1.0)
    .scaleEffect(draggedFeedItem == feedURI && isDragging ? 0.95 : 1.0)
    .accessibility(label: Text("Timeline"))
    .accessibilityValue(selected ? "Selected" : "")
    .accessibility(hint: Text("Double tap to open the Timeline feed"))
    .accessibilityAddTraits(.isButton)
  }

  @ViewBuilder
  private func feedContextMenu(
    feedURI: String,
    title: String,
    category: String,
    uri: ATProtocolURI?
  ) -> some View {
    let isSystemFeed = SystemFeedTypes.isTimelineFeed(feedURI)
    let isPinned = category == "pinned" || category == "default" || (viewModel?.isPinnedSync(feedURI) == true)

    if feedURI != defaultFeed {
      Button {
        Task {
          await viewModel?.setDefaultFeed(feedURI)
        }
      } label: {
        Label(
          String(localized: "Make Default", comment: "Context menu action to make a feed the user's default feed"),
          systemImage: "star"
        )
      }
    }

    if !isSystemFeed || !isPinned {
      Button {
        Task {
          await viewModel?.togglePinStatus(for: feedURI)
        }
      } label: {
        Label(
          isPinned
            ? String(localized: "Unpin Feed", comment: "Context menu action to unpin a feed")
            : String(localized: "Pin Feed", comment: "Context menu action to pin a feed"),
          systemImage: isPinned ? "pin.slash" : "pin"
        )
      }
    }

    if let uri {
      let isList = uri.uriString().contains("/app.bsky.graph.list/")
      Button {
        let destination: NavigationDestination = isList ? .list(uri) : .feed(uri)
        isDrawerOpen = false
        sceneContext.navigationManager.navigate(to: destination)
      } label: {
        Label(
          isList
            ? String(localized: "List Info", comment: "Context menu action to view details for a list")
            : String(localized: "Feed Info", comment: "Context menu action to view details for a custom feed"),
          systemImage: "info.circle"
        )
      }
    }

    if !isSystemFeed {
      Divider()
      Button(role: .destructive) {
        pendingFeedRemoval = PendingFeedRemoval(uri: feedURI, title: title)
      } label: {
        Label(
          String(localized: "Remove Feed", comment: "Context menu action to remove a saved or pinned feed"),
          systemImage: "trash"
        )
      }
    }
  }

  /// The background for a selectable feed cell. `isSelected` cells should read
  /// as clearly chosen in both light and dark mode; unselected cells stay quiet.
  /// `isDropTarget` briefly highlights a drag-drop target.
  @ViewBuilder
  private func selectionBackground(
    isSelected: Bool,
    isDropTarget: Bool,
    radius: Radius? = nil
  ) -> some View {
    let shape = (radius ?? cardCornerRadius).shape
    if isDropTarget {
      shape
        .fill(catbirdTheme.surface(.card))
        .overlay(
          shape.strokeBorder(catbirdTheme.accentChrome, lineWidth: 2)
        )
    } else if isSelected {
      shape
        .fill(catbirdTheme.surface(.elevated))
        .overlay(
          shape.strokeBorder(catbirdTheme.accentChrome, lineWidth: 1)
        )
    } else {
      Color.clear
    }
  }

  @ViewBuilder
  private func feedPlaceholder(for title: String) -> some View {
    CatbirdSymbolTile.monogram(for: title)
  }

  /// The feed search toggle lives in the bottom toolbar on iOS; macOS has no bottom bar.
  private var searchTogglePlacement: ToolbarItemPlacement {
    #if os(iOS)
    .bottomBar
    #else
    .automatic
    #endif
  }

  // MARK: - Body
  var body: some View {
    mainContent
    .toolbar {
      ToolbarItem(placement: searchTogglePlacement) {
        Button {
          if isSearchBarVisible {
            searchText = ""
            isSearchBarVisible = false
            isFeedSearchFocused = false
          } else {
            isSearchBarVisible = true
          }
        } label: {
          Label("Search your feeds", systemImage: "magnifyingglass")
        }
        .opacity(inSideDrawer && !isDrawerOpen ? 0 : 1)
        .allowsHitTesting(!inSideDrawer || isDrawerOpen)
        .accessibilityHidden(inSideDrawer && !isDrawerOpen)
        .accessibilityIdentifier("feeds.search.toggle")
      }
    }
    .task(id: searchText) {
      applySearchFilter()
    }
    .applyFeedsPageModifiers(
      viewModel: viewModel,
      appState: appState,
      isEditingFeeds: $isEditingFeeds,
      isDrawerOpen: $isDrawerOpen,
      showAddFeedSheet: $showAddFeedSheet,
      discoveryInitialQuery: discoveryInitialQuery,
      onOpenDiscoveredFeed: { feed in
        selectedFeed = .feed(feed.uri)
        currentFeedName = feed.displayName
        showAddFeedSheet = false
        isDrawerOpen = false
      },
      isShowingAccountSwitcher: $isShowingAccountSwitcher,
      showProtectedSystemFeedAlert: $showProtectedSystemFeedAlert,
      lastProtectedFeedAction: lastProtectedFeedAction,
      showErrorAlert: $showErrorAlert,
      errorAlertMessage: $errorAlertMessage,
      onAppear: handleOnAppear,
      onDisappear: handleOnDisappear,
      onAccountSwitch: handleAccountSwitch,
      currentUserDID: currentUserDID
    )
    // The profile header always belongs to the account being shown.
    .task(id: appState.userDID) {
      if viewModel == nil {
        viewModel = FeedsStartPageViewModel(appState: appState)
      }
      profile = nil
      guard appState.isAuthenticated else { return }
      if !inSideDrawer || isDrawerOpen {
        await appState.probeCircleCapabilitiesIfNeeded()
      }
      await loadUserProfile()
    }
    .onChange(of: isDrawerOpen) { _, opened in
      guard opened, appState.isAuthenticated else { return }
      Task { await appState.probeCircleCapabilitiesIfNeeded() }
    }
    .confirmationDialog(
      String(
        localized: "Remove \"\(pendingFeedRemoval?.title ?? "")\"?",
        comment: "Confirmation dialog title before removing a saved or pinned feed — variable is the feed name"
      ),
      isPresented: Binding(
        get: { pendingFeedRemoval != nil },
        set: { if !$0 { pendingFeedRemoval = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button("Remove Feed", role: .destructive) {
        guard let removal = pendingFeedRemoval else { return }
        pendingFeedRemoval = nil
        Task { await viewModel?.removeFeed(removal.uri) }
      }
      Button("Cancel", role: .cancel) {
        pendingFeedRemoval = nil
      }
    } message: {
      Text(
        "This feed will be removed from your pinned and saved feeds. You can add it again anytime from Discover Feeds.",
        comment: "Confirmation dialog message before removing a saved or pinned feed"
      )
    }
  }
  
  @ViewBuilder
  private var mainContent: some View {
    GeometryReader { geometry in
      let availableWidth = geometry.size.width
      let contentWidth = availableWidth

      standardContent(contentWidth: contentWidth, topInset: max(0, geometry.safeAreaInsets.top))
    }
    .onGeometryChange(for: CGSize.self) { geometry in
      geometry.size
    } action: { size in
      measuredContainerSize = size
    }
    .frame(maxWidth: .infinity)
    .overlay {
      // Full-screen loading/initialization overlays
      loadingOverlay()
      initializationOverlay()
    }
  }

  @ViewBuilder
  private func standardContent(contentWidth: CGFloat, topInset: CGFloat) -> some View {
      ScrollView {
        VStack(spacing: 0) {
          accountHeaderView(topInset: topInset)

          // Main content below the banner
          feedsContent(contentWidth: contentWidth)
            .frame(maxWidth: contentWidth)
        }
        .frame(maxWidth: contentWidth, alignment: .center)
      }
      // Refreshes from the banner pull rather than `.refreshable`, whose control
      // holds the drawer down with the banner stretched while it runs.
      .flexibleHeaderScrollView(onRefresh: { await handleRefresh() })
      .onScrollGeometryChange(for: Bool.self) { geometry in
        // The top bar (status bar + close button) is roughly 56pt below the
        // banner's top inset, so its bottom edge meets the account row here.
        geometry.contentOffset.y + geometry.contentInsets.top > max(0, bannerHeight - 56)
      } action: { _, scrolledPast in
        hasScrolledPastBanner = scrolledPast
      }
      .frame(width: contentWidth)
      .frame(maxWidth: drawerWidth)
      .clipped()
      .ignoresSafeArea(edges: [.top, .bottom])
      .modifier(DrawerAwareScrollBackground(showsTopEdgeEffect: hasScrolledPastBanner))
  }

  private func handleRefresh() async {
    guard let viewModel else { return }
    await viewModel.fetchFeedGenerators()
    await viewModel.fetchListDetails()
    await refreshFeedLists()
    if appState.isAuthenticated {
      await loadUserProfile()
    }
  }
  
  private func handleOnAppear() {
    Task {
      // Track current user for account switch detection
      currentUserDID = appState.userDID

      if viewModel == nil {
        viewModel = FeedsStartPageViewModel(appState: appState)
      }
      guard let vm = viewModel else { return }
      vm.startAuthObservation()

      await vm.initializeWithModelContext(modelContext)
      await refreshFeedLists()
      isInitialized = true

      Motion.withAnimation(Motion.enter.delay(0.1), reduceMotion: reduceMotion) {
        isLoaded = true
      }

      if stateInvalidationSubscriber == nil {
        stateInvalidationSubscriber = FeedsStartPageStateSubscriber(
          viewModel: vm,
          updateFilteredFeeds: { await refreshFeedLists() }
        )
        appState.stateInvalidationBus.subscribe(stateInvalidationSubscriber!)
      }
    }
  }

  private func handleAccountSwitch() {
    // Reset state when account changes
    isInitialized = false
    isLoaded = false
    profile = nil
    currentUserDID = appState.userDID

    let newVM = FeedsStartPageViewModel(appState: appState)
    viewModel = newVM

    // Re-run initialization for the new account
    Task {
      await newVM.initializeWithModelContext(modelContext)
      await refreshFeedLists()
      isInitialized = true

      Motion.withAnimation(Motion.enter.delay(0.1), reduceMotion: reduceMotion) {
        isLoaded = true
      }
    }
  }
  
  private func handleOnDisappear() {
    if let subscriber = stateInvalidationSubscriber {
      appState.stateInvalidationBus.unsubscribe(subscriber)
      stateInvalidationSubscriber = nil
    }
    viewModel?.cancel()
  }

  // (Drawer-level close/search/bookmarks moved to ContentView native toolbar)

  private func openCurrentUserProfile() {
    let userDID = appState.userDID
    sceneContext.navigationManager.navigate(to: .profile(userDID))
    isDrawerOpen = false
  }

  private func openAccountSwitcherFromHeader() {
    #if os(iOS)
    PlatformHaptics.rigid()
    #endif
    isShowingAccountSwitcher = true
  }

  @ViewBuilder
  private func accountHeaderView(topInset: CGFloat) -> some View {
    Button(action: openCurrentUserProfile) {
      VStack(spacing: 0) {
        accountHeaderBanner(topInset: topInset)
        accountHeaderIdentityCard
      }
      .frame(maxWidth: drawerWidth)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .highPriorityGesture(
      LongPressGesture().onEnded { _ in
        openAccountSwitcherFromHeader()
      }
    )
    .accessibilityElement(children: .combine)
    .accessibilityLabel("My Profile")
    .accessibilityValue(profile?.displayName ?? profile?.handle.description ?? "Your account")
    .accessibilityHint("Double tap to view your profile. Long press to switch accounts.")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction(named: "Switch account", openAccountSwitcherFromHeader)
    .accessibilityIdentifier("feeds.profileHeader")
  }

  private func accountHeaderBanner(topInset: CGFloat) -> some View {
    // Keep the concentric clip inside the stretch transform, and preserve
    // the safe-area reflection behind the drawer's native top controls.
    FeedBannerArtwork(topInset: topInset) {
      bannerImageView
    }
    .modifier(DrawerBannerInset())
    .flexibleHeaderContent(height: bannerHeight + topInset)
    .catbirdElevation(.floating)
    .background(inSideDrawer ? Color.clear : catbirdTheme.surface(.card))
  }

  private var accountHeaderIdentityCard: some View {
    FeedsAccountIdentity(
      displayName: profile?.displayName,
      handle: profile?.handle.description,
      avatarSize: avatarSize
    ) {
      accountAvatar
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity)
    .background {
      if !inSideDrawer {
        Radius.xl.shape
          .fill(catbirdTheme.surface(.elevated))
      }
    }
    .modifier(LaunchpadGlassChip(radius: .xl, isEnabled: inSideDrawer))
    .contentShape(Radius.xl.shape)
    .padding(.horizontal, horizontalPadding)
    .padding(.top, Space.md)
    .padding(.bottom, Space.sm)
    .background(accountHeaderCardBackground)
  }

  private var accountHeaderCardBackground: Color {
    inSideDrawer
      ? Color.clear
      : Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme)
  }

  @ViewBuilder
  private var accountAvatar: some View {
    if let avatarURL = profile?.finalAvatarURL() {
      AsyncProfileImage(url: avatarURL, size: avatarSize, did: profile?.did.didString(), labels: profile?.labels)
    } else {
      Circle()
        .fill(catbirdTheme.surface(.card))
        .overlay {
          Text(profile?.handle.description.prefix(1).uppercased() ?? "?")
            .appFont(size: avatarSize * 0.4)
            .foregroundStyle(catbirdTheme.accentText)
        }
    }
  }

  @ViewBuilder
  private var feedsTitleRow: some View {
    let layout = dynamicTypeSize.isAccessibilitySize || drawerWidth < 320
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.md))
      : AnyLayout(HStackLayout(spacing: Space.md))
    layout {
        Text("Feeds")
            .appFont(AppTextRole.title2.weight(.bold))
            .foregroundStyle(drawerPrimaryTextColor)
            .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: Space.md) {
            addFeedButton()

            // Layout-mode toggle (grid <-> list). Persisted via @AppStorage.
            Button {
                #if os(iOS)
                PlatformHaptics.rigid()
                #endif
                Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
                    layoutModeRaw = (layoutMode == .grid ? FeedsLayoutMode.list : FeedsLayoutMode.grid).rawValue
                }
            } label: {
                hitTarget44(
                  Image(systemName: layoutMode.toggleSymbol)
                    .appFont(size: 16)
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(Color.accentColor)
                )
                .modifier(LaunchpadGlassCircle(isEnabled: inSideDrawer))
            }
            .accessibilityLabel(layoutMode.accessibilityLabel)
            .accessibilityAddTraits(.isButton)

            if isEditingFeeds {
                Button {
                    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
                        isEditingFeeds = false
                    }
                } label: {
                    hitTarget44(
                      Image(systemName: "checkmark")
                        .appFont(size: 16)
                        .foregroundStyle(Color.accentColor)
                    )
                    .modifier(LaunchpadGlassCircle(isEnabled: inSideDrawer))
                }
                .accessibilityLabel("Done Editing")
                .accessibilityAddTraits(.isButton)
            } else {
                Button {
                    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
                        isEditingFeeds = true
                    }
                } label: {
                    hitTarget44(
                      Image(systemName: "pencil")
                        .appFont(size: 16)
                        .foregroundStyle(Color.accentColor)
                    )
                    .modifier(LaunchpadGlassCircle(isEnabled: inSideDrawer))
                }
                .accessibility(label: Text("Edit Feeds"))
                .accessibility(hint: Text("Double tap to enter edit mode"))
                .accessibilityAddTraits(.isButton)
            }
        }

    }
    .catbirdAnimation(Motion.instant, value: isEditingFeeds)
  }

  @ViewBuilder
  private func feedsContent(contentWidth: CGFloat) -> some View {
      VStack(spacing: 0) {
          // Scoped to just this row's three glass circles (search, grid/list
          // toggle, edit/done) — a small container INSIDE scroll content,
          // scrolling with it, is safe. A container SPANNING scrolling/clipped
          // content from outside is not: the hoisted glass pass ignores clips
          // and leaks off-screen glass layers as ghost cards (see the launchpad
          // pager's history of this bug). Do not wrap anything larger than the
          // title row.
          Group {
            if #available(iOS 26.0, macOS 26.0, *) {
              GlassEffectContainer(spacing: Space.sm) {
                feedsTitleRow
              }
            } else {
              feedsTitleRow
            }
          }
              .padding(.top, Space.sm)
              .padding(.bottom, Space.md)

          VStack(spacing: gridSpacing) {
              if isSearchBarVisible {
                HStack(spacing: Space.sm) {
                  Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                  TextField("Search your feeds", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($isFeedSearchFocused)
                    .submitLabel(.search)
                    .accessibilityIdentifier("feeds.search.field")
                  Button {
                    searchText = ""
                    isSearchBarVisible = false
                    isFeedSearchFocused = false
                  } label: {
                    Image(systemName: "xmark.circle.fill")
                      .foregroundStyle(.secondary)
                  }
                  .accessibilityLabel("Close feed search")
                }
                .padding(Space.md)
                .catbirdGlass(.regular, in: cardCornerRadius.shape, interactive: true)
                .task { isFeedSearchFocused = true }
              }

              if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                 filteredPinnedFeeds.isEmpty, filteredSavedFeeds.isEmpty {
                  Button {
                      discoveryInitialQuery = searchText
                      showAddFeedSheet = true
                  } label: {
                      Label("Discover more feeds", systemImage: "magnifyingglass")
                          .frame(minHeight: ControlHeight.minHitTarget)
                  }
                  .accessibilityHint("Search community feeds using your current search")
              }

              // Big default feed hero paired with optional compact Circles companion tile
              if showDefaultFeedHero {
                  defaultFeedAndCirclesHero(contentWidth: contentWidth)
              } else {
                  let circlesMode = FeedsDrawerCirclesPolicy.displayMode(
                      isCirclesAvailable: appState.circlesOffered,
                      showCirclesEntry: showCirclesEntry,
                      isEditingFeeds: isEditingFeeds,
                      isAccessibilityDynamicType: true,
                      drawerWidth: contentWidth > 0 ? contentWidth : drawerWidth
                  )
                  if case .entry = circlesMode {
                      FeedsCirclesEntryButton(
                          layout: .stackedCapsule,
                          isEditingFeeds: isEditingFeeds,
                          isCirclesEnabled: appState.circlesEnabled,
                          isEnablingCircles: isEnablingCircles,
                          onTap: handleCirclesEntryTap,
                          onHide: hideCirclesEntry
                      )
                      .padding(.vertical, Space.xs)
                  } else if circlesMode == .editModeRestorePill {
                      FeedsCirclesRestorePill(action: restoreCirclesEntry)
                          .padding(.vertical, Space.xs)
                  }
              }

              // Pinned feeds section - hide empty header outside edit mode when only default feed is pinned
              let additionalPinnedFeeds = displayFeeds(filteredPinnedFeeds, category: "pinned")
              if !additionalPinnedFeeds.isEmpty || isEditingFeeds {
                  sectionHeader(title: "Pinned", systemImage: "pin.fill")
                  if !additionalPinnedFeeds.isEmpty {
                      gridSection(for: filteredPinnedFeeds, category: "pinned")
                  } else {
                      emptyPinnedDropTarget
                  }
              }

              // Saved feeds section
              if !filteredSavedFeeds.isEmpty {
                  sectionHeader(title: "Saved", systemImage: "bookmark.fill")
                  gridSection(for: filteredSavedFeeds, category: "saved")
              }

              manageLibraryShortcut

              // Extra space at bottom
              Spacer(minLength: Space.xxl * 4)  // 96
          }
          .modifier(FeedNativeReorderContainer { sources, category, before in
            Task {
              await viewModel?.applyFeedReorder(sources: sources, category: category, before: before)
              if category == "default", let feed = sources.first,
                 viewModel?.cachedPinnedFeeds.first == feed {
                if SystemFeedTypes.isTimelineFeed(feed) {
                  selectedFeed = .timeline
                  currentFeedName = "Timeline"
                } else if let uri = try? ATProtocolURI(uriString: feed) {
                  selectedFeed = feed.contains("/app.bsky.graph.list/") ? .list(uri) : .feed(uri)
                  currentFeedName = viewModel?.displayName(for: uri) ?? "Feed"
                }
              }
            }
          })
          .catbirdAnimation(Motion.enter, value: isEditingFeeds)
          .catbirdAnimation(Motion.instant, value: layoutMode)
      }
      .padding(.horizontal, horizontalPadding)
      .padding(.bottom, Space.xl)
      .frame(maxWidth: .infinity)
      .background(
        inSideDrawer
          ? Color.clear
          : Color(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
      )
  }

  // MARK: - Overlays

  private var emptyPinnedDropTarget: some View {
    HStack(spacing: Space.sm) {
      Image(systemName: "pin.circle")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(isEmptyPinnedDropTarget ? catbirdTheme.accentText : catbirdTheme.text(.tertiary))
        .accessibilityHidden(true)
      Text(
        "Drop feeds here to pin",
        comment: "Placeholder drop target in Edit mode when no additional feeds are pinned below the default feed"
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(isEmptyPinnedDropTarget ? catbirdTheme.accentText : catbirdTheme.text(.secondary))
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.lg)
    .padding(.horizontal, Space.md)
    .background(
      Radius.md.shape
        .strokeBorder(
          isEmptyPinnedDropTarget ? catbirdTheme.accentChrome : catbirdTheme.border(.subtle),
          style: StrokeStyle(lineWidth: 1, dash: [6, 4])
        )
    )
    .contentShape(Radius.md.shape)
    .onDrop(
      of: [UTType.plainText.identifier],
      delegate: EmptyPinnedFeedDropDelegate(
        viewModel: viewModel,
        isTargeted: $isEmptyPinnedDropTarget,
        resetDragState: resetDragState
      )
    )
    .accessibilityIdentifier("feeds.pinned.emptyDropTarget")
  }

  private var manageLibraryShortcut: some View {
    Button {
      isDrawerOpen = false
      sceneContext.presentSettings(.savedFeeds)
    } label: {
      HStack(spacing: Space.sm) {
        Image(systemName: "rectangle.stack")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.accentText)
          .accessibilityHidden(true)
        Text(
          "Manage Library",
          comment: "Shortcut button in the Feeds drawer opening Feed Library settings"
        )
        .appFont(AppTextRole.subheadline.weight(.medium))
        .foregroundStyle(catbirdTheme.text(.primary))
        Spacer()
        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.md)
      .frame(minHeight: ControlHeight.minHitTarget)
      .catbirdCard(.panel, radius: .md)
      .catbirdElevation(.raised)
    }
    .buttonStyle(.plain)
    .padding(.top, Space.sm)
    .accessibilityIdentifier("feeds.manageLibrary")
  }

  @ViewBuilder
  private func loadingOverlay() -> some View {
    if viewModel?.isLoading == true {
      (inSideDrawer
        ? Color.clear
        : Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
        .ignoresSafeArea()
        .overlay {
          ProgressView("Loading feeds…")
        }
        .contentShape(Rectangle())
        .allowsHitTesting(true)
    }
  }

  @ViewBuilder
  private func initializationOverlay() -> some View {
    if !isInitialized {
      (inSideDrawer
        ? Color.clear
        : Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
        .ignoresSafeArea()
        .overlay {
          ProgressView("Loading your feeds…")
        }
        .contentShape(Rectangle())
        .allowsHitTesting(true)
    }
  }
  
  // MARK: - Banner Image Components
  
  @ViewBuilder
  private var bannerImageView: some View {
    Group {
      if let bannerURL = profile?.banner?.url {
        LazyImage(url: bannerURL) { state in
          if let image = state.image {
            Color.clear
              .overlay {
                image
                  .resizable()
                  .aspectRatio(contentMode: .fill)
              }
              .overlay {
                catbirdTheme.shadowColor()
                  .blendMode(SwiftUI.BlendMode.overlay)
              }
              .clipped()
          } else if state.error != nil {
            fallbackGradientBanner
          } else {
            fallbackGradientBanner
              .overlay(ProgressView().tint(catbirdTheme.onAccent))
          }
        }
      } else {
        defaultGradientBanner
      }
    }
    .clipped()
  }

  
  @ViewBuilder
  private var fallbackGradientBanner: some View {
    BrandGradientFill()
  }
  
  @ViewBuilder
  private var defaultGradientBanner: some View {
    BrandGradientFill()
  }
}

/// Readable account identity shared by the live header and visual fixtures.
/// Artwork remains a separate surface so banner colors cannot obscure text.
struct FeedsAccountIdentity<Avatar: View>: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  let displayName: String?
  let handle: String?
  let avatarSize: CGFloat
  @ViewBuilder var avatar: () -> Avatar

  private var name: String {
    if let displayName, !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return displayName
    }
    return handle.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Your account", comment: "Fallback display name for the signed-in user's account")
  }

  var body: some View {
    let layout = dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.md))
      : AnyLayout(HStackLayout(alignment: .center, spacing: Space.md))
    layout {
      avatar()
        .frame(width: avatarSize, height: avatarSize)
        .clipShape(Circle())
        .accessibilityHidden(true)

      HStack(spacing: Space.sm) {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(name)
            .appFont(AppTextRole.headline)
            .foregroundStyle(.primary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
          if let handle, !handle.isEmpty {
            Text(verbatim: "@\(handle)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      }
    }
  }
}

struct FeedsDefaultFeedLabel<Icon: View>: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  let name: String
  let isSelected: Bool
  @ViewBuilder var icon: () -> Icon

  var body: some View {
    HStack(spacing: Space.md) {
      icon()
        .catbirdElevation(.raised)
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("Default Feed")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
        Text(name)
          .appFont(AppTextRole.headline)
          .foregroundStyle(isSelected ? AnyShapeStyle(catbirdTheme.accentText) : AnyShapeStyle(.primary))
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: isSelected ? "checkmark.circle.fill" : "chevron.forward")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(checkmarkStyle)
        .accessibilityHidden(true)
    }
    .multilineTextAlignment(.leading)
  }

  private var checkmarkStyle: AnyShapeStyle {
    isSelected ? AnyShapeStyle(catbirdTheme.accentChrome) : AnyShapeStyle(.secondary)
  }
}

/// Pairs the hero Default Feed pill with the redesigned Circles companion tile on a single
/// equal-height row (or stacks a compact 44pt capsule under Accessibility Dynamic Type /
/// narrow widths). Wrapped in a local `GlassEffectContainer` so the pair renders cleanly
/// in one Liquid Glass pass without leaking off-screen layers.
struct FeedsDefaultAndCirclesRow<DefaultFeedContent: View>: View {
  let displayMode: FeedsDrawerCirclesDisplayMode
  let isEditingFeeds: Bool
  let isCirclesEnabled: Bool
  let isEnablingCircles: Bool
  let onOpenCircles: () -> Void
  let onHideCircles: () -> Void
  let onRestoreCircles: () -> Void
  @ViewBuilder let defaultFeed: () -> DefaultFeedContent

  private var isPairedHorizontal: Bool {
    displayMode == .entry(.companionTile)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      heroContainer
      if displayMode == .editModeRestorePill {
        FeedsCirclesRestorePill(action: onRestoreCircles)
          .reportFeedsDrawerFrame("restoreCircles")
          .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
      }
    }
    .padding(.vertical, Space.sm)
    .catbirdAnimation(Motion.enter, value: displayMode)
    .catbirdAnimation(Motion.instant, value: isEditingFeeds)
  }

  @ViewBuilder
  private var heroContainer: some View {
    heroLayout
  }

  @ViewBuilder
  private var heroLayout: some View {
    let layout = isPairedHorizontal
      ? AnyLayout(HStackLayout(alignment: .center, spacing: Space.sm))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: Space.sm))
    layout {
      defaultFeed()

      if case .entry(let circlesLayout) = displayMode {
        FeedsCirclesEntryButton(
          layout: circlesLayout,
          isEditingFeeds: isEditingFeeds,
          isCirclesEnabled: isCirclesEnabled,
          isEnablingCircles: isEnablingCircles,
          onTap: onOpenCircles,
          onHide: onHideCircles
        )
        .reportFeedsDrawerFrame("circles")
        .transition(.opacity.combined(with: .scale(scale: 0.92)))
      }
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// Calm neutral Liquid Glass companion entry for Circles beside Default Feed,
/// switching to a compact 44pt capsule pill under Accessibility Dynamic Type or narrow drawers.
struct FeedsCirclesEntryButton: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.layoutDirection) private var layoutDirection
  let layout: FeedsDrawerCirclesLayout
  let isEditingFeeds: Bool
  let isCirclesEnabled: Bool
  let isEnablingCircles: Bool
  let onTap: () -> Void
  let onHide: () -> Void

  var body: some View {
    switch layout {
    case .companionTile:
      companionTile
    case .stackedCapsule:
      stackedCapsule
    }
  }

  private var companionTile: some View {
    Button(action: onTap) {
      VStack(spacing: Space.xs) {
        circlesSymbolView
        Text("Circles")
          .appFont(AppTextRole.caption.weight(.medium))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)
          .minimumScaleFactor(0.85)
      }
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.sm)
      .frame(width: FeedsDrawerCirclesPolicy.companionTileWidth)
      .frame(minHeight: ControlHeight.minHitTarget, maxHeight: .infinity)
      .catbirdGlass(.regular, in: Radius.xl.shape, interactive: !isEditingFeeds)
      .contentShape(Radius.xl.shape)
    }
    .buttonStyle(.plain)
    .contextMenu {
      if !isEditingFeeds {
        Button(action: onHide) {
          Label("Hide Circles", systemImage: "eye.slash")
        }
      }
    }
    .accessibilityLabel("Circles")
    .accessibilityHint(primaryAccessibilityHint)
    .accessibilityAction(named: "Hide Circles") {
      onHide()
    }
    .accessibilityIdentifier("feeds.circles.entry")
    .overlay(alignment: .topTrailing) {
      if isEditingFeeds {
        GeometryReader { geometry in
          hideCirclesBadgeButton.position(
            x: layoutDirection == .rightToLeft ? Space.sm : geometry.size.width - Space.sm,
            y: Space.sm
          )
        }
        .transition(.scale.combined(with: .opacity))
      }
    }
  }

  private var stackedCapsule: some View {
    HStack(spacing: Space.sm) {
      Button(action: onTap) {
        HStack(spacing: Space.sm) {
          circlesSymbolView
          Text("Circles")
            .appFont(AppTextRole.subheadline.weight(.medium))
            .foregroundStyle(catbirdTheme.text(.primary))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
          Spacer(minLength: Space.xs)
          if !isEditingFeeds {
            Image(systemName: "chevron.forward")
              .catbirdSymbol(.inline, weight: .semibold)
              .foregroundStyle(catbirdTheme.text(.tertiary))
              .accessibilityHidden(true)
          }
        }
        .padding(.leading, Space.lg)
        .padding(.trailing, isEditingFeeds ? 0 : Space.lg)
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .contextMenu {
        if !isEditingFeeds {
          Button(action: onHide) {
            Label("Hide Circles", systemImage: "eye.slash")
          }
        }
      }
      .accessibilityLabel("Circles")
      .accessibilityHint(primaryAccessibilityHint)
      .accessibilityAction(named: "Hide Circles") {
        onHide()
      }
      .accessibilityIdentifier("feeds.circles.entry")

      if isEditingFeeds {
        hideCirclesBadgeButton
          .transition(.scale.combined(with: .opacity))
      }
    }
    .padding(.trailing, isEditingFeeds ? Space.xs : 0)
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
    .catbirdGlass(.regular, in: Radius.capsule, interactive: !isEditingFeeds)
    .contentShape(Radius.capsule)
  }

  @ViewBuilder
  private var circlesSymbolView: some View {
    if isEnablingCircles {
      ProgressView()
        .controlSize(.small)
        .frame(width: IconSize.md, height: IconSize.md)
    } else {
      Image(systemName: "person.2")
        .catbirdSymbol(.row, weight: .medium)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .accessibilityHidden(true)
    }
  }

  private var hideCirclesBadgeButton: some View {
    Button(action: onHide) {
      Image(systemName: "minus.circle.fill")
        .catbirdSymbol(.row, weight: .semibold, renderingMode: .multicolor)
        .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Hide Circles")
    .accessibilityHint("Hides Circles from the Feeds menu")
    .accessibilityIdentifier("feeds.circles.hide")
    .reportFeedsDrawerFrame("hideCircles")
  }

  private var primaryAccessibilityHint: Text {
    if isEditingFeeds {
      return Text("Editing — tap Hide Circles to hide this shortcut")
    }
    return isCirclesEnabled
      ? Text("Opens Circles feed and closes drawer")
      : Text("Asks permission to use Circles, then opens Circles feed")
  }
}

/// Compact edit-mode recovery pill shown only while editing feeds and Circles is hidden.
struct FeedsCirclesRestorePill: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.sm) {
        Image(systemName: "plus.circle")
          .catbirdSymbol(.compact, weight: .semibold)
          .foregroundStyle(catbirdTheme.accentText)
          .accessibilityHidden(true)
        Text("Show Circles")
          .appFont(AppTextRole.subheadline.weight(.medium))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)
      }
      .padding(.horizontal, Space.lg)
      .frame(minHeight: ControlHeight.minHitTarget)
      .catbirdGlass(.regular, in: Radius.capsule, interactive: true)
      .contentShape(Radius.capsule)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Show Circles")
    .accessibilityHint("Restores the Circles shortcut beside your default feed")
    .accessibilityIdentifier("feeds.circles.restore")
  }
}

#if DEBUG
extension EnvironmentValues {
  @Entry var feedsDrawerFrameObserver: ((String, CGRect) -> Void)? = nil
}

struct FeedsDrawerLayoutProbe: ViewModifier {
  nonisolated static let coordinateSpace = "feedsDrawerLayout"
  let id: String
  @Environment(\.feedsDrawerFrameObserver) private var observeFrame

  @ViewBuilder
  func body(content: Content) -> some View {
    if let observeFrame {
      content.onGeometryChange(for: CGRect.self) { geometry in
        geometry.frame(in: .named(Self.coordinateSpace))
      } action: { frame in
        observeFrame(id, frame)
      }
    } else {
      content
    }
  }
}
#endif

extension View {
  func reportFeedsDrawerFrame(_ id: String) -> some View {
    #if DEBUG
    modifier(FeedsDrawerLayoutProbe(id: id))
    #else
    self
    #endif
  }
}

struct FeedsGridFeedLabel<Icon: View>: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  let title: String
  let isSelected: Bool
  let iconSize: CGFloat
  let itemWidth: CGFloat
  @ViewBuilder var icon: () -> Icon

  var body: some View {
    VStack(spacing: Space.sm) {
      icon()
        .frame(width: iconSize, height: iconSize)
        .catbirdClip(.md)
        .catbirdElevation(.raised)
        .overlay(alignment: .bottomTrailing) {
          if isSelected {
            Image(systemName: "checkmark.circle.fill")
              .catbirdSymbol(.row, weight: .semibold)
              .foregroundStyle(catbirdTheme.onAccent, catbirdTheme.accentChrome)
              .background(catbirdTheme.accentChrome, in: Circle())
              .padding(Space.xs)
              .accessibilityHidden(true)
          }
        }
      Text(title)
        .appFont(AppTextRole.footnote)
        .fontWeight(isSelected ? .semibold : .regular)
        .foregroundStyle(titleStyle)
        .lineLimit(2)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(Space.sm)
    .frame(width: itemWidth)
  }

  private var titleStyle: AnyShapeStyle {
    isSelected ? AnyShapeStyle(catbirdTheme.accentText) : AnyShapeStyle(.primary)
  }
}

// Helper Extensions
extension Optional where Wrapped == String {
  var isNilOrEmpty: Bool {
    self == nil || self?.isEmpty == true
  }
}

// MARK: - State Invalidation Subscriber
@MainActor
final class FeedsStartPageStateSubscriber: StateInvalidationSubscriber {
  weak var viewModel: FeedsStartPageViewModel?
  var updateFilteredFeeds: (() async -> Void)?
  private let logger = Logger(subsystem: "blue.catbird", category: "FeedsStartPageStateSubscriber")

  init(viewModel: FeedsStartPageViewModel, updateFilteredFeeds: @escaping () async -> Void) {
    self.viewModel = viewModel
    self.updateFilteredFeeds = updateFilteredFeeds
  }

  func handleStateInvalidation(_ event: StateInvalidationEvent) async {
    switch event {
    case .feedListChanged:
      logger.debug("Feed list changed event received - refreshing feeds")
      // Refresh the feed generators and update caches
      await viewModel?.fetchFeedGenerators()
      await viewModel?.updateCaches()
      // Update the filtered feeds to refresh the UI with animation
      await MainActor.run {
        Motion.withAnimation(Motion.enter, reduceMotion: CatbirdAccessibilityRuntime.isReduceMotionEnabled) {
          Task {
            await updateFilteredFeeds?()
          }
        }
      }
    default:
      break
    }
  }

nonisolated func isInterestedIn(_ event: StateInvalidationEvent) -> Bool {
    switch event {
    case .feedListChanged:
      return true
    default:
      return false
    }
  }
}


// MARK: - View Modifier Extension
extension View {
    func applyFeedsPageModifiers(
        viewModel: FeedsStartPageViewModel?,
        appState: AppState,
        isEditingFeeds: Binding<Bool>,
        isDrawerOpen: Binding<Bool>,
        showAddFeedSheet: Binding<Bool>,
        discoveryInitialQuery: String,
        onOpenDiscoveredFeed: @escaping (AppBskyFeedDefs.GeneratorView) -> Void,
        isShowingAccountSwitcher: Binding<Bool>,
        showProtectedSystemFeedAlert: Binding<Bool>,
        lastProtectedFeedAction: String,
        showErrorAlert: Binding<Bool>,
        errorAlertMessage: Binding<String>,
        onAppear: @escaping () -> Void,
        onDisappear: @escaping () -> Void,
        onAccountSwitch: @escaping () -> Void,
        currentUserDID: String?
    ) -> some View {
        self
            .modifier(DrawerAwareThemedBackground(themeManager: appState.themeManager, appSettings: appState.appSettings))
            .configuredToolbar(
                appState: appState,
                isDrawerOpen: isDrawerOpen,
                showErrorAlert: showErrorAlert,
                errorAlertMessage: errorAlertMessage,
                onAppear: onAppear,
                onDisappear: onDisappear,
                onAccountSwitch: onAccountSwitch,
                currentUserDID: currentUserDID
            )
            .configuredSheets(
                showAddFeedSheet: showAddFeedSheet,
                discoveryInitialQuery: discoveryInitialQuery,
                onOpenDiscoveredFeed: onOpenDiscoveredFeed,
                isShowingAccountSwitcher: isShowingAccountSwitcher,
                showProtectedSystemFeedAlert: showProtectedSystemFeedAlert,
                lastProtectedFeedAction: lastProtectedFeedAction
            )
            .configuredDataObservers(
                viewModel: viewModel,
                errorAlertMessage: errorAlertMessage,
                showErrorAlert: showErrorAlert
            )
    }
}

// Skips the opaque themed background when the start page is rendered inside
// the side drawer overlay, so the drawer's Liquid Glass / material is visible.
private struct DrawerAwareThemedBackground: ViewModifier {
    let themeManager: ThemeManager
    let appSettings: AppSettings
    #if os(iOS)
    @Environment(\.inSideDrawer) private var inSideDrawer
    #else
    private let inSideDrawer = false
    #endif

    func body(content: Content) -> some View {
        if inSideDrawer {
            content
        } else {
            content.themedPrimaryBackground(themeManager, appSettings: appSettings)
        }
    }
}

private struct DrawerAwareScrollBackground: ViewModifier {
    let showsTopEdgeEffect: Bool
    #if os(iOS)
    @Environment(\.inSideDrawer) private var inSideDrawer
    #else
    private let inSideDrawer = false
    #endif

    func body(content: Content) -> some View {
        if inSideDrawer {
            content
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .modifier(DrawerBannerScrollEdgeModifier(isHidden: !showsTopEdgeEffect))
        } else {
            content
        }
    }
}

/// While the banner is on screen it supplies its own blur behind the top
/// controls, and the system scroll edge effect would cover that artwork with the
/// drawer's backdrop color. Once the banner has scrolled away the effect returns,
/// so rows passing under the status bar and close button fade instead of
/// colliding with them.
private struct DrawerBannerScrollEdgeModifier: ViewModifier {
  let isHidden: Bool

  func body(content: Content) -> some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      content.scrollEdgeEffectHidden(isHidden, for: .top)
    } else {
      content
    }
  }
}

/// Clips the drawer banner to a uniform radius measured from its top corners.
/// The modifier's zero horizontal inset keeps the banner full-bleed.
private struct DrawerBannerInset: ViewModifier {
    #if os(iOS)
    @Environment(\.inSideDrawer) private var inSideDrawer
    #else
    private let inSideDrawer = false
    #endif

    func body(content: Content) -> some View {
        if inSideDrawer {
            #if os(iOS)
            content
                .modifier(ConcentricBannerClip())
            #else
            content
            #endif
        } else {
            content
        }
    }
}

private extension View {
    func configuredToolbar(
        appState: AppState,
        isDrawerOpen: Binding<Bool>,
        showErrorAlert: Binding<Bool>,
        errorAlertMessage: Binding<String>,
        onAppear: @escaping () -> Void,
        onDisappear: @escaping () -> Void,
        onAccountSwitch: @escaping () -> Void,
        currentUserDID: String?
    ) -> some View {
        // Remove global SwiftUI .toolbar usage to keep actions confined to the drawer.
        // Lifecycle and alerts remain here; UI buttons are rendered inside the drawer view itself.
        self
            .onAppear(perform: onAppear)
            .onDisappear(perform: onDisappear)
            .onChange(of: appState.userDID) { oldDID, newDID in
                // Detect account switch - only trigger if we had a previous DID and it changed
                if let currentDID = currentUserDID, currentDID != newDID {
                    onAccountSwitch()
                }
            }
            .alert("Something Went Wrong", isPresented: showErrorAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorAlertMessage.wrappedValue)
            }
    }
    
    func configuredSheets(
        showAddFeedSheet: Binding<Bool>,
        discoveryInitialQuery: String,
        onOpenDiscoveredFeed: @escaping (AppBskyFeedDefs.GeneratorView) -> Void,
        isShowingAccountSwitcher: Binding<Bool>, 
        showProtectedSystemFeedAlert: Binding<Bool>,
        lastProtectedFeedAction: String
    ) -> some View {
        self
            .sheet(isPresented: showAddFeedSheet) {
                AddFeedSheet(initialQuery: discoveryInitialQuery, onOpen: onOpenDiscoveredFeed)
                    .catbirdSheetChrome(
                        detents: [.large],
                        dragIndicator: .visible,
                        prefersLiquidGlass: true
                    )
            }
            .sheet(isPresented: isShowingAccountSwitcher) {
                AccountSwitcherView()
                    .environment(AppStateManager.shared)
                    .catbirdSheetChrome(
                        detents: [.medium, .large],
                        dragIndicator: .visible,
                        prefersLiquidGlass: true
                    )
            }
            .alert("System Feed Protected", isPresented: showProtectedSystemFeedAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("\(lastProtectedFeedAction) cannot be performed on system feeds like Timeline/Following as they are required for the app to function correctly.")
            }
    }
    
    @ViewBuilder
    func configuredDataObservers(
        viewModel: FeedsStartPageViewModel?,
        errorAlertMessage: Binding<String>,
        showErrorAlert: Binding<Bool>
    ) -> some View {
        if let viewModel {
            self
                .onChange(of: viewModel.cachedPinnedFeeds) { _, _ in
                    Task { await viewModel.updateCaches() }
                }
                .onChange(of: viewModel.cachedSavedFeeds) { _, _ in
                    Task { await viewModel.updateCaches() }
                }
                .task {
                    // Retry fetching generators if we don't have them after initial load
                    try? await Task.sleep(for: .seconds(1))
                    if viewModel.feedGenerators.isEmpty {
                        await viewModel.fetchFeedGenerators()
                    }
                }
                .onChange(of: viewModel.feedGenerators) { _, _ in
                    Task { await viewModel.updateCaches() }
                }
                .onChange(of: viewModel.errorMessage) { _, newError in
                    if let errorMsg = newError {
                        errorAlertMessage.wrappedValue = errorMsg
                        showErrorAlert.wrappedValue = true
                    }
                }
        } else {
            self
        }
    }
}
#if DEBUG
#Preview("FeedsStartPage") {
  AsyncPreviewContent { appState in
    FeedsStartPage(
      appState: appState,
      selectedFeed: .constant(.timeline),
      currentFeedName: .constant("Following"),
      isDrawerOpen: .constant(false)
    )
  }
}
#endif

// Keep the legacy drag delegates on SDKs and systems predating native reordering.
private extension View {
  @ViewBuilder
  func feedLegacyDragAndDrop<Legacy: View>(@ViewBuilder legacy: (Self) -> Legacy) -> some View {
    #if compiler(>=6.4)
    if #available(iOS 27.0, macOS 27.0, *) {
      self
    } else {
      legacy(self)
    }
    #else
    legacy(self)
    #endif
  }
}

private extension DynamicViewContent {
  @ViewBuilder
  func feedReorderable(collectionID: String) -> some View {
    #if compiler(>=6.4)
    if #available(iOS 27.0, macOS 27.0, *) {
      self.reorderable(collectionID: collectionID)
    } else {
      self
    }
    #else
    self
    #endif
  }
}

private struct PendingFeedRemoval: Identifiable {
  let uri: String
  let title: String
  var id: String { uri }
}

private struct EmptyPinnedFeedDropDelegate: DropDelegate {
  let viewModel: FeedsStartPageViewModel?
  @Binding var isTargeted: Bool
  let resetDragState: @MainActor @Sendable () -> Void

  func dropEntered(info: DropInfo) {
    isTargeted = true
  }

  func dropExited(info: DropInfo) {
    isTargeted = false
  }

  func performDrop(info: DropInfo) -> Bool {
    isTargeted = false
    guard let provider = info.itemProviders(for: [UTType.plainText]).first else {
      resetDragState()
      return false
    }
    let vm = viewModel
    let reset = resetDragState
    provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
      let feedURI: String?
      if let data = item as? Data {
        feedURI = String(data: data, encoding: .utf8)
      } else if let string = item as? String {
        feedURI = string
      } else if let nsString = item as? NSString {
        feedURI = nsString as String
      } else {
        feedURI = nil
      }
      Task { @MainActor in
        if let feedURI, !feedURI.isEmpty {
          await vm?.applyFeedReorder(sources: [feedURI], category: "pinned", before: nil)
        }
        reset()
      }
    }
    return true
  }
}

private struct FeedNativeReorderContainer: ViewModifier {
  let move: ([String], String, String?) -> Void

  @ViewBuilder
  func body(content: Content) -> some View {
    #if compiler(>=6.4)
    if #available(iOS 27.0, macOS 27.0, *) {
      content.reorderContainer(for: String.self, itemID: \.self, in: String.self) { difference in
        let before: String?
        switch difference.destination.position {
        case .before(let uri): before = uri
        case .end: before = nil
        }
        move(difference.sources, difference.destination.collectionID, before)
      }
    } else {
      content
    }
    #else
    content
    #endif
  }
}
