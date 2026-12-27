//
//  MacOSSettingsView.swift
//  Catbird
//
//  Native macOS two-column System Settings layout replacing the single-column iOS sheet
//  inside the macOS Settings window.
//

#if os(macOS)
import Petrel
import SwiftUI

// MARK: - macOS Settings Sidebar Pane Model

/// Top-level selectable destinations in the macOS Settings sidebar.
enum MacOSSettingsPane: Hashable, Sendable {
  case screen(SettingsScreenID)
  case dataBackup

  var title: String {
    switch self {
    case .screen(let id):
      return id.title
    case .dataBackup:
      return String(localized: "Data & Backup", comment: "macOS Settings sidebar item for Data & Backup.")
    }
  }

  var systemImage: String {
    switch self {
    case .screen(let id):
        return id.systemImage
    case .dataBackup:
      return "externaldrive.fill"
    }
  }

  var iconFamily: SettingsIconFamily {
    switch self {
    case .screen(let id):
        return id.iconFamily
    case .dataBackup:
      return .advanced
    }
  }

  /// Resolves any deep-linked `SettingsScreenID` to its top-level sidebar category.
  static func rootPane(for screen: SettingsScreenID) -> MacOSSettingsPane {
    switch screen {
    case .home, .accountSecurity, .accountDetails, .automationLabel:
      return .screen(.accountSecurity)
    case .privacyInteractions, .visibility, .activityPrivacy, .defaultPostInteractions:
      return .screen(.privacyInteractions)
    case .messages:
      return .screen(.messages)
    case .notifications, .activitySubscriptions:
      return .screen(.notifications)
    case .feedsDiscovery, .feedFiltering, .smartFilters, .threads, .discovery, .interests,
         .intelligenceOnboarding, .originalsOnlyAccounts, .feedLibrary, .verification:
      return .screen(.feedsDiscovery)
    case .askCatbird:
      return .screen(.askCatbird)
    case .moderation, .moderationInbox, .moderationInboxNotifications, .labelers, .mutedAccounts, .mutedThreads, .blockedAccounts:
      return .screen(.moderation)
    case .mediaLinks, .externalMedia:
      return .screen(.mediaLinks)
    case .language:
      return .screen(.language)
    case .appearance, .appIcon:
      return .screen(.appearance)
    case .accessibility, .textReadability:
      return .screen(.accessibility)
    case .supportCatbird:
      return .screen(.supportCatbird)
    case .helpAbout, .help, .blueskyHelpCenter, .about, .licenses:
      return .screen(.helpAbout)
    case .advanced, .providers, .systemLogs, .cache, .troubleshooting:
      return .screen(.advanced)
    }
  }

  /// Filters `SettingsCatalog.search` for macOS, omitting iOS-only App Icon entries.
  static func filteredSearchResults(
    for query: String,
    supportsBiometrics: Bool = false
  ) -> [SettingsSearchEntry] {
    SettingsCatalog.search(query).filter { entry in
      entry.target.screen != .appIcon
    }
  }

  static func symbol(for screen: SettingsScreenID) -> String {
    if screen == .messages { return "bubble.left.and.bubble.right" }
    if screen == .askCatbird { return "sparkles" }
    if screen == .supportCatbird { return "heart.fill" }
    switch family(for: screen) {
    case .account: return "person.fill"
    case .privacy: return "hand.raised.fill"
    case .notifications: return "bell.fill"
    case .feeds: return "rectangle.stack.fill"
    case .moderation: return "shield.fill"
    case .media: return "play.rectangle.fill"
    case .language: return "character.bubble.fill"
    case .appearance: return "paintbrush.fill"
    case .accessibility: return "accessibility"
    case .support: return "questionmark.circle.fill"
    case .advanced: return "gearshape.2.fill"
    }
  }

  static func family(for screen: SettingsScreenID) -> SettingsIconFamily {
    switch screen {
    case .accountSecurity, .accountDetails, .automationLabel: return .account
    case .privacyInteractions, .visibility, .activityPrivacy, .messages, .defaultPostInteractions: return .privacy
    case .notifications, .activitySubscriptions: return .notifications
    case .feedsDiscovery, .feedFiltering, .smartFilters, .threads, .discovery, .interests,
         .intelligenceOnboarding, .originalsOnlyAccounts, .feedLibrary, .verification, .askCatbird: return .feeds
    case .moderation, .moderationInbox, .moderationInboxNotifications, .labelers, .mutedAccounts, .mutedThreads, .blockedAccounts: return .moderation
    case .mediaLinks, .externalMedia: return .media
    case .language: return .language
    case .appearance, .appIcon: return .appearance
    case .accessibility, .textReadability: return .accessibility
    case .helpAbout, .supportCatbird, .help, .blueskyHelpCenter, .about, .licenses, .home: return .support
    case .advanced, .providers, .systemLogs, .cache, .troubleshooting: return .advanced
    }
  }
}

// MARK: - Native macOS Settings View

struct MacOSSettingsView: View {
  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.catbirdTheme) private var theme

  @State private var selectedPane: MacOSSettingsPane? = .screen(.accountSecurity)
  @State private var activeControlFocus: SettingsControlID?
  @State private var detailPath: [SettingsTarget] = []
  @State private var searchQuery = ""
  @State private var draftGuard = SettingsDraftGuard()
    @State private var profileLoader = SettingsProfileLoader()
  @State private var showingAccounts = false
    @State private var departureCoordinator = SettingsDepartureCoordinator<PendingDeparture>()
  @State private var loadedDID: String?

  private enum PendingDeparture {
    case switchPane(MacOSSettingsPane, SettingsTarget?)
    case openAccounts
  }

  init(initialTarget: SettingsTarget? = nil) {
    if let initialTarget, initialTarget.screen != .home {
      let root = MacOSSettingsPane.rootPane(for: initialTarget.screen)
      _selectedPane = State(initialValue: root)
      if case .screen(let rootScreen) = root, rootScreen == initialTarget.screen {
        _activeControlFocus = State(initialValue: initialTarget.control)
      } else {
        _detailPath = State(initialValue: [initialTarget])
      }
    }
  }

  private var sidebarSelectionBinding: Binding<MacOSSettingsPane?> {
    Binding(
      get: { selectedPane },
      set: { newPane in
        guard let newPane, newPane != selectedPane else { return }
        requestDeparture(.switchPane(newPane, nil))
      }
    )
  }

  private var trimmedSearch: String {
    searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var body: some View {
    NavigationSplitView {
      sidebarContent
        .navigationSplitViewColumnWidth(min: 252, ideal: 288, max: 340)
    } detail: {
      detailContent
    }
    .navigationSplitViewStyle(.balanced)
    .frame(minWidth: 740, minHeight: 520)
    .macOSThemedWindowSurface()
    .environment(\.settingsDraftGuard, draftGuard)
    .sheet(isPresented: $showingAccounts) {
      AccountSwitcherView()
        .environment(appStateManager)
    }
      .modifier(
        SettingsDepartureAlertsModifier(
          coordinator: departureCoordinator,
          dialogMessage: "Save or discard changes for this account before leaving this section.",
          onResolve: resolveDeparture(save:)
        )
      )
    .onAppear {
      consumePendingDeepLinkIfNeeded()
    }
    .onChange(of: MacOSSettingsRouteCoordinator.shared.pendingTarget) { _, _ in
      consumePendingDeepLinkIfNeeded()
    }
    .task(id: appState.userDID) {
      if loadedDID != nil, loadedDID != appState.userDID {
        detailPath = []
        activeControlFocus = nil
      }
      loadedDID = appState.userDID
        profileLoader.reset()
        await profileLoader.loadProfile(
          for: appState.userDID,
          appState: appState,
          appStateManager: appStateManager
        )
    }
  }

  // MARK: - Sidebar

  private var sidebarContent: some View {
    VStack(spacing: 0) {
      accountHeaderButton
        .padding(.horizontal, Space.sm)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.xs)

      List(selection: sidebarSelectionBinding) {
        if trimmedSearch.isEmpty {
          ForEach(SettingsCatalog.homeGroups, id: \.0) { groupTitle, screens in
            Section(groupTitle) {
              ForEach(screens, id: \.self) { screen in
                sidebarRow(for: .screen(screen))
                  .tag(MacOSSettingsPane.screen(screen))
                  .accessibilityIdentifier("settings.category." + screen.rawValue)
              }
            }
          }

          #if DEBUG
          if CatbirdFeatures.repositoryTools {
            Section("Public Repository Data") {
              sidebarRow(for: .dataBackup)
                .tag(MacOSSettingsPane.dataBackup)
            }
          }
          #endif
        } else {
          searchResultsSection
        }
      }
      .listStyle(.sidebar)
    }
    .searchable(text: $searchQuery, placement: .sidebar, prompt: "Search settings")
  }

  private var accountHeaderButton: some View {
    let cached = appStateManager.authentication.getCachedProfileData(for: appState.userDID)
      let profile = profileLoader.profile
    let handle = profile?.handle.description ?? appState.currentUserProfile?.handle.description ?? cached?.handle
    let rawDisplayName = profile?.displayName ?? appState.currentUserProfile?.displayName ?? cached?.displayName
    let displayName = rawDisplayName.flatMap { value in
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
    let title = displayName
      ?? handle.map { "@\($0)" }
      ?? String(localized: "Current Account", comment: "Fallback header name in macOS Settings when account profile is loading.")
    let avatarURL = profile?.finalAvatarURL() ?? appState.currentUserProfile?.finalAvatarURL() ?? cached?.avatarURL

    return Button {
      requestDeparture(.openAccounts)
    } label: {
      HStack(spacing: Space.md) {
        CatbirdAvatar(
          url: avatarURL,
          displayName: displayName,
          handle: handle,
          size: AvatarSize.md,
          shape: .circle,
          did: appState.userDID,
          labels: profile?.labels
        )

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(title)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
            .truncationMode(.tail)

          if let handle, displayName != nil {
            Text(verbatim: "@\(handle)")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
              .truncationMode(.tail)
            } else if profileLoader.isLoadingProfile && handle == nil {
            Text("Loading account…")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
          } else {
            Text("Switch or add account")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          }

            if let profileError = profileLoader.profileError {
              Text(profileError)
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
                .lineLimit(2)
            }
        }

        Spacer(minLength: 0)

        Image(systemName: "chevron.up.chevron.down")
          .catbirdSymbol(.inline, weight: .semibold)
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
      .frame(minHeight: ControlHeight.minHitTarget)
      .catbirdCard(.panel, radius: .md)
      .macOSHoverSurface(radius: .md)
    }
    .buttonStyle(.plain)
    .help(Text("Switch or add an account", comment: "Tooltip for macOS Settings account switcher header."))
    .accessibilityIdentifier("settings.accountSwitcher")
    .accessibilityElement(children: .combine)
  }

  private func sidebarRow(for pane: MacOSSettingsPane) -> some View {
    HStack(spacing: Space.sm) {
      SettingsCategoryIcon(systemImage: pane.systemImage, family: pane.iconFamily)
        .scaleEffect(0.78)
        .frame(width: IconSize.lg, height: IconSize.lg)

      Text(pane.title)
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.primary))
        .lineLimit(1)
        .truncationMode(.tail)

      if case .screen(.moderation) = pane {
        Spacer(minLength: 0)
        ModerationInboxUnreadBadge()
      }
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .contentShape(Rectangle())
  }

  @ViewBuilder
  private var searchResultsSection: some View {
      let results = MacOSSettingsPane.filteredSearchResults(for: trimmedSearch)
    Section("Search Results") {
      if results.isEmpty {
        Text("No settings found. Try autoplay, muted words, or text size.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .padding(.vertical, Space.xs)
      } else {
        ForEach(results) { entry in
          Button {
            let root = MacOSSettingsPane.rootPane(for: entry.target.screen)
            requestDeparture(.switchPane(root, entry.target))
          } label: {
            HStack(spacing: Space.sm) {
              SettingsCategoryIcon(
                  systemImage: entry.target.screen.systemImage,
                  family: entry.target.screen.iconFamily
              )
              .scaleEffect(0.75)
              .frame(width: IconSize.lg, height: IconSize.lg)

              VStack(alignment: .leading, spacing: Space.hairline) {
                Text(entry.title)
                  .appFont(AppTextRole.subheadline.weight(.medium))
                  .foregroundStyle(theme.text(.primary))
                  .lineLimit(1)
                  Text(
                    SettingsSearchSummaryFormatter.summary(
                      for: entry,
                      appState: appState,
                      appLockEnabled: appStateManager.appLock.isEnabled,
                      appLockTimeout: appStateManager.appLock.timeout
                    )
                  )
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(theme.text(.secondary))
                  .lineLimit(2)
              }
              Spacer(minLength: 0)
            }
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("settings.result." + (entry.target.control?.rawValue ?? entry.target.screen.rawValue))
        }
      }
    }
  }

  // MARK: - Detail Pane

  private var detailContent: some View {
    NavigationStack(path: $detailPath) {
      Group {
        switch selectedPane {
        case .screen(let screen):
          SettingsDestinationView(target: SettingsTarget(screen: screen, control: activeControlFocus))
            .id("\(appState.userDID)-\(screen.rawValue)-\(activeControlFocus?.rawValue ?? "none")")
        case .dataBackup:
          DataBackupSettingsView()
        case nil:
          ContentUnavailableView {
            Label("Settings", systemImage: "gearshape")
          } description: {
            Text("Choose a category from the sidebar.")
          }
        }
      }
      .navigationDestination(for: SettingsTarget.self) { target in
        SettingsDestinationView(target: target)
      }
    }
    .formStyle(.grouped)
    .scrollContentBackground(.hidden)
    .background(theme.surface(.grouped))
  }

  // MARK: - Deep Link & Unsaved Departure Guard

  private func consumePendingDeepLinkIfNeeded() {
    guard let target = MacOSSettingsRouteCoordinator.shared.consumeTarget(),
          target.screen != .home else {
      return
    }
    let root = MacOSSettingsPane.rootPane(for: target.screen)
    requestDeparture(.switchPane(root, target))
  }

    private func requestDeparture(_ action: PendingDeparture) {
      departureCoordinator.requestDeparture(
        action,
        draftGuard: draftGuard,
        appState: appState,
        appStateManager: appStateManager,
        onComplete: performDeparture
      )
    }

    private func resolveDeparture(save: Bool) {
      departureCoordinator.resolveDeparture(
        save: save,
        draftGuard: draftGuard,
        appState: appState,
        onComplete: performDeparture
      )
    }

  private func performDeparture(_ action: PendingDeparture) {
    switch action {
    case .openAccounts:
      showingAccounts = true
    case .switchPane(let pane, let target):
      applyNavigation(to: pane, target: target)
    }
  }

  private func applyNavigation(to pane: MacOSSettingsPane, target: SettingsTarget?) {
    selectedPane = pane
    if let target {
      if case .screen(let rootScreen) = pane, rootScreen == target.screen {
        detailPath = []
        activeControlFocus = target.control
      } else {
        activeControlFocus = nil
        detailPath = [target]
      }
    } else {
      activeControlFocus = nil
      detailPath = []
    }
  }
}
#endif
