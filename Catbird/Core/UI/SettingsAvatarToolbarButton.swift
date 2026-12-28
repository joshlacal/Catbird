import SwiftUI
import Petrel

struct SettingsAvatarToolbarButton: View {
  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.scenePhase) private var scenePhase
  @MainActor private static var lastKnownAccountDIDs: Set<String> = []
  @MainActor private static var lastProfileRefreshTime: Date?
  private static let refreshThrottleInterval: TimeInterval = 600 // 10 minutes
  private static let menuAvatarSize: CGFloat = AvatarSize.sm
  /// The accounts and avatars the menu shows. Re-rendering an open menu scrolls it back to
  /// the top, and SwiftUI does not say when a menu closes. So once the menu has been opened,
  /// changes wait for a moment it is certainly closed: an item was chosen, the button
  /// came back on screen, or the app became active.
  @State private var menuRows: [AccountMenuRow] = []
  @State private var avatarImages: [String: PlatformImage] = [:]
  @State private var menuPresence = AccountMenuPresence()
  @State private var activeFilterCount: Int = 0

  let action: () -> Void
  let onOpenProfile: (() -> Void)?
  let onOpenQuickFilters: (() -> Void)?

  /// - Parameter onOpenQuickFilters: Pass it on feed screens to list Quick Filters under View Profile.
  init(
    onOpenProfile: (() -> Void)? = nil,
    onOpenQuickFilters: (() -> Void)? = nil,
    action: @escaping () -> Void
  ) {
    self.onOpenProfile = onOpenProfile
    self.onOpenQuickFilters = onOpenQuickFilters
    self.action = action
  }

  var body: some View {
    let accounts = appStateManager.authentication.availableAccounts
    let rows = accounts.map(AccountMenuRow.init)

    // Equatable, so live account and avatar updates read here never re-render the menu
    // unless the snapshot it shows has changed.
    AccountMenu(
      rows: menuRows,
      avatars: avatarImages,
      activeFilterCount: activeFilterCount,
      presence: menuPresence,
      onOpenProfile: onOpenProfile,
      onOpenQuickFilters: onOpenQuickFilters,
      onOpenSettings: action,
      onItemChosen: applyHeldChanges
    )
    .equatable()
    .onAppear(perform: applyHeldChanges)
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { applyHeldChanges() }
    }
    .onChange(of: rows, initial: true) { _, latest in
      showRows(latest)
    }
    .task(id: accountsTaskID(accounts)) {
      await refreshAccountProfiles(for: accounts)
      await loadAvatars(for: appStateManager.authentication.availableAccounts)
    }
    .modifier(
      QuickFilterCountObserverModifier(
        isEnabled: onOpenQuickFilters != nil,
        activeFilterCount: $activeFilterCount
      )
    )
  }

  // MARK: - Menu Stability

  private func showRows(_ rows: [AccountMenuRow]) {
    if menuPresence.mayBeOpen {
      menuPresence.heldRows = rows
    } else if menuRows != rows {
      menuRows = rows
    }
  }

  private func showAvatars(_ avatars: [String: PlatformImage]) {
    if menuPresence.mayBeOpen {
      menuPresence.heldAvatars.merge(avatars) { current, _ in current }
    } else {
      avatarImages.merge(avatars) { current, _ in current }
    }
  }

  private func applyHeldChanges() {
    menuPresence.mayBeOpen = false
    if let rows = menuPresence.heldRows {
      menuPresence.heldRows = nil
      if menuRows != rows { menuRows = rows }
    }
    if !menuPresence.heldAvatars.isEmpty {
      avatarImages.merge(menuPresence.heldAvatars) { current, _ in current }
      menuPresence.heldAvatars = [:]
    }
  }

  /// Re-runs when the saved accounts or the active account change.
  private func accountsTaskID(_ accounts: [AuthenticationManager.AccountInfo]) -> [String] {
    accounts.map(\.did) + [appState.userDID]
  }

  /// Refreshes saved accounts' names and avatars so the menu never falls back to an identifier.
  /// Throttled to avoid network requests and UserDefaults churn on every tab switch or toolbar appearance,
  /// but refreshes immediately whenever the account list changes or an account lacks cached profile data.
  @MainActor
  private func refreshAccountProfiles(for accounts: [AuthenticationManager.AccountInfo]) async {
    let currentDIDs = Set(accounts.map(\.did))
    let accountListChanged = currentDIDs != Self.lastKnownAccountDIDs
    let anyMissingProfile = accounts.contains { $0.cachedAvatarURL == nil || $0.cachedDisplayName == nil }
    let now = Date()
    if !accountListChanged && !anyMissingProfile,
       let last = Self.lastProfileRefreshTime,
       now.timeIntervalSince(last) < Self.refreshThrottleInterval {
      return
    }
    guard let client = appState.atProtoClient else { return }
    Self.lastKnownAccountDIDs = currentDIDs
    Self.lastProfileRefreshTime = now
    await appStateManager.authentication.refreshCachedAccountProfiles(using: client)
  }

  /// Shows already-cached avatars at once, then loads the rest concurrently and publishes
  /// them in one update, held back until the menu closes if it is open.
  @MainActor
  private func loadAvatars(for accounts: [AuthenticationManager.AccountInfo]) async {
    var cached: [String: PlatformImage] = [:]
    for account in accounts where avatarImages[account.did] == nil {
      cached[account.did] = AvatarImageLoader.shared.cachedAvatar(
        did: account.did, avatarURL: account.cachedAvatarURL, size: Self.menuAvatarSize)
    }
    if !cached.isEmpty { showAvatars(cached) }
    let missing = accounts.filter { avatarImages[$0.did] == nil && cached[$0.did] == nil }
    guard !missing.isEmpty else { return }
    let client = appState.atProtoClient
    let size = Self.menuAvatarSize
    let loaded = await withTaskGroup(of: (String, PlatformImage?).self) { group in
      for account in missing {
        let did = account.did
        let avatarURL = account.cachedAvatarURL
        group.addTask {
          let image = await AvatarImageLoader.shared.loadAvatar(
            did: did,
            client: client,
            avatarURL: avatarURL,
            size: size
          )
          return (did, image)
        }
      }
      var results: [String: PlatformImage] = [:]
      for await (did, image) in group {
        if let image { results[did] = image }
      }
      return results
    }
    guard !Task.isCancelled, !loaded.isEmpty else { return }
    showAvatars(loaded)
  }
}

// MARK: - Account Menu Labels

/// Text for an account in the quick-switch menu. Never shows a DID: display name,
/// then handle, then "Loading…" until the account's profile arrives.
/// For Atmosphere Group sessions (`Session.member`), includes `via @member` attribution.
struct AccountMenuLabels: Equatable {
  let title: String
  let subtitle: String?
  let isGroupSession: Bool

  init(account: AuthenticationManager.AccountInfo) {
    self.init(
      displayName: account.cachedDisplayName,
      handle: AuthenticationManager.AccountInfo.loginHandleCandidate(account.cachedHandle)
        ?? AuthenticationManager.AccountInfo.loginHandleCandidate(account.handle),
      approvingMemberHandle: account.approvingMemberHandle,
      approvingMemberDID: account.approvingMemberDID
    )
  }

  init(
    displayName: String?,
    handle: String?,
    approvingMemberHandle: String? = nil,
    approvingMemberDID: String? = nil
  ) {
    let validHandle = GroupSessionPresentation.sanitizedHandle(handle)
    let validName = GroupSessionPresentation.sanitizedDisplayName(displayName)
    let hasGroupAttribution =
      GroupSessionPresentation.viaMemberLabel(
        memberHandle: approvingMemberHandle,
        memberDID: approvingMemberDID
      ) != nil
    isGroupSession = hasGroupAttribution

    if let validName {
      title = validName
      subtitle = GroupSessionPresentation.menuSubtitle(
        hasTitleFromDisplayName: true,
        groupHandle: validHandle,
        memberHandle: approvingMemberHandle,
        memberDID: approvingMemberDID
      )
    } else if let validHandle {
      title = "@\(validHandle)"
      subtitle = GroupSessionPresentation.menuSubtitle(
        hasTitleFromDisplayName: false,
        groupHandle: validHandle,
        memberHandle: approvingMemberHandle,
        memberDID: approvingMemberDID
      )
    } else {
      title = String(localized: "Loading…", comment: "Placeholder in account switcher menu while account profile is loading.")
      subtitle = GroupSessionPresentation.viaMemberLabel(
        memberHandle: approvingMemberHandle,
        memberDID: approvingMemberDID
      )
    }
  }
}
