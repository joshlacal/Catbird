import Petrel
import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.dismiss) private var dismiss
    @State private var draftGuard = SettingsDraftGuard()
    @State private var path: [SettingsTarget] = []
    @State private var searchQuery = ""
  @State private var profileLoader = SettingsProfileLoader()
    @State private var showingAccounts = false
  @State private var departureCoordinator = SettingsDepartureCoordinator<Departure>()
    /// The account whose settings were last loaded; a change of account resets navigation.
    @State private var loadedDID: String?
    private enum Departure { case close, accounts, profile }
    /// True when pushed onto an existing navigation stack (a settings link opened in a tab) rather than presented as its own sheet.
    let isEmbedded: Bool

    /// Opens Settings at `initialTarget` (used by bsky.app/settings links); `nil` opens the home list.
    init(initialTarget: SettingsTarget? = nil, isEmbedded: Bool = false) {
        self.isEmbedded = isEmbedded
        _path = State(initialValue: initialTarget.map { $0.screen == .home ? [] : [$0] } ?? [])
    }

    var body: some View {
        if isEmbedded {
            home
        } else {
            NavigationStack(path: $path) { home }
                .environment(\.settingsDraftGuard, draftGuard)
                // Some Settings rows open app content (a feed, a list). That lands on the tab behind this sheet, so close Settings to show it.
                .onChange(of: appNavigationDepth) { oldDepth, newDepth in
                    if newDepth > oldDepth { requestDeparture(.close) }
                }
        .interactiveDismissDisabled(
          appState.appSettings.hasPendingChanges || draftGuard.hasChanges
            || departureCoordinator.resolvingDeparture
        )
        }
    }

    private var home: some View {
        ScrollViewReader { proxy in
            Form {
                SettingsPersistenceStatusSection(settings: appState.appSettings)
                Section {
                    accountHeader.id(HomeScrollAnchor.accountHeader)
                    if !appState.userDID.isEmpty {
                        Button {
                            requestDeparture(.profile)
                        } label: {
                            SettingsNavigationRow(
                                title: "View Profile",
                                systemImage: "person.crop.circle",
                                family: .account
                            )
                        }
                        .accessibilityIdentifier("settings.viewProfile")
                    }
                }
                if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ForEach(SettingsCatalog.homeGroups, id: \.0) { group in
                        Section(group.0) {
                            ForEach(group.1, id: \.self) { screen in
                                homeRow(for: screen)
                                    .accessibilityIdentifier("settings.category." + screen.rawValue)
                            }
                        }
                    }
                } else {
                    Section("Search Results") {
                        let results = SettingsCatalog.search(searchQuery).filter { $0.target.control?.rawValue != "account.appLock" || AppStateManager.shared.authentication.biometricType != .none }
                        if results.isEmpty {
                            Text("No settings found. Try a setting name, such as autoplay, muted words, or text size.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(results) { entry in
                            NavigationLink(value: entry.target) {
                SettingsNavigationRow(
                  localizedTitle: entry.title,
                  summary: SettingsSearchSummaryFormatter.summary(for: entry, appState: appState),
                  systemImage: entry.target.screen.systemImage,
                  family: entry.target.screen.iconFamily
                )
                            }
                            .accessibilityIdentifier("settings.result." + (entry.target.control?.rawValue ?? entry.target.screen.rawValue))
                        }
                    }
                }
            }
            // Search keeps the Form's offset, and on iPhone the field sits in the bottom
            // toolbar, so results shown after scrolling would start above the top edge.
            .onChange(of: searchQuery) { _, query in
                guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                // The Local Settings warning, when it shows, sits above the account header.
                if SettingsPersistenceStatusSection.isShown(for: appState.appSettings) {
                    proxy.scrollTo(SettingsPersistenceStatusSection.firstRowID, anchor: .top)
                } else {
                    proxy.scrollTo(HomeScrollAnchor.accountHeader, anchor: .top)
                }
            }
        }
        .navigationTitle("Settings")
        .searchable(text: $searchQuery, prompt: "Search settings")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .modifier(SettingsTargetDestinations(isEnabled: !isEmbedded))
        .toolbar {
            if !isEmbedded {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close Settings", systemImage: "xmark") { requestDeparture(.close) }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("settings.close")
            .disabled(departureCoordinator.resolvingDeparture)
                }
            }
        }
        .sheet(isPresented: $showingAccounts) {
            AccountSwitcherView()
                .environment(AppStateManager.shared)
                .environment(sceneContext)
        }
    .modifier(
      SettingsDepartureAlertsModifier(
        coordinator: departureCoordinator,
        dialogMessage: "Save or discard changes for this account before leaving Settings or choosing another account.",
        onResolve: resolveDeparture(save:)
      )
    )
        .task(id: appState.userDID) {
            // Keep a deep-linked starting screen on first load; reset only when the account changes.
            if loadedDID != nil, loadedDID != appState.userDID { path = [] }
            loadedDID = appState.userDID
      profileLoader.reset()
      await profileLoader.loadProfile(for: appState.userDID, appState: appState)
        }
    }

    private enum HomeScrollAnchor: Hashable {
        case accountHeader
    }

    private var appNavigationDepth: Int {
        sceneContext.navigationManager.tabPaths.values.reduce(0) { $0 + $1.count }
    }

    private var accountHeader: some View {
        let cached = AppStateManager.shared.authentication.getCachedProfileData(for: appState.userDID)
    let profile = profileLoader.profile
        let handle = profile?.handle.description ?? cached?.handle
        let displayName = (profile?.displayName ?? cached?.displayName).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        // Without a display name the handle becomes the title, so it isn't repeated underneath.
        let name = displayName ?? handle.map { "@\($0)" } ?? String(localized: "Current Account", comment: "Fallback header name when account display name and handle are unavailable.")
        return Button { requestDeparture(.accounts) } label: {
            HStack(spacing: Space.md) {
                ProfileAvatarView(url: profile?.finalAvatarURL() ?? cached?.avatarURL, fallbackText: String((handle ?? "?").prefix(1)).uppercased(), size: 44)
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(name).appFont(AppTextRole.headline).foregroundStyle(Color.primary)
                    if let handle, displayName != nil { Text(verbatim: "@\(handle)").appFont(AppTextRole.subheadline).foregroundStyle(Color.secondary) }
                    Text("Switch or add an account").appFont(AppTextRole.caption).foregroundStyle(Color.secondary)
          if profileLoader.isLoadingProfile && handle == nil {
            Text("Loading account…").appFont(AppTextRole.caption).foregroundStyle(Color.secondary)
          }
          if let profileError = profileLoader.profileError {
            Text(profileError).appFont(AppTextRole.caption).foregroundStyle(Color.secondary)
          }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").appFont(AppTextRole.footnote).fontWeight(.semibold).foregroundStyle(Color(platformColor: PlatformColor.platformTertiaryLabel)).accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("settings.accountSwitcher")
        .accessibilityElement(children: .combine)
    }

  private func requestDeparture(_ action: Departure) {
    departureCoordinator.requestDeparture(
      action,
      draftGuard: draftGuard,
      appState: appState,
      onComplete: completeDeparture
    )
  }

  private func resolveDeparture(save: Bool) {
    departureCoordinator.resolveDeparture(
      save: save,
      draftGuard: draftGuard,
      appState: appState,
      onComplete: completeDeparture
    )
  }
    private func completeDeparture(_ action: Departure) {
        switch action {
        case .close:
            dismiss()
        case .accounts:
            showingAccounts = true
        case .profile:
            let did = appState.userDID
            if !isEmbedded { dismiss() }
            if !did.isEmpty {
                sceneContext.navigationManager.navigate(to: .profile(did))
            }
        }
    }
    @ViewBuilder private func homeRow(for screen: SettingsScreenID) -> some View {
        if screen == .moderation {
            NavigationLink(value: SettingsTarget(screen: screen)) {
                HStack {
          SettingsNavigationRow(
            localizedTitle: screen.title, summary: summary(for: screen),
            systemImage: screen.systemImage, family: screen.iconFamily)
                    Spacer(minLength: 0)
                    ModerationInboxUnreadBadge()
                }
            }
        } else {
      SettingsLink(
        screen: screen,
        summary: summary(for: screen),
        systemImage: screen.systemImage,
        family: screen.iconFamily
      )
        }
    }

    private func summary(for screen: SettingsScreenID) -> String {
        switch screen {
        case .accountSecurity: String(localized: "Handle, devices, app lock, sign out", comment: "Settings home row summary.")
        case .privacyInteractions: String(localized: "Who can reply, quote, and see your posts", comment: "Settings home row summary.")
        case .notifications: String(localized: "Push alerts and what you hear about", comment: "Settings home row summary.")
        case .messages: String(localized: "Encrypted chat, backup, and who can message you", comment: "Settings home row summary.")
        case .feedsDiscovery: String(localized: "Your feeds, filters, threads, and discovery", comment: "Settings home row summary.")
        case .askCatbird: String(localized: "Model preference, writing tools, and chat history", comment: "Settings home row summary.")
        case .moderation: String(localized: "Inbox, muted and blocked, sensitive content", comment: "Settings home row summary.")
        case .mediaLinks: String(localized: "Autoplay, in-app links, embedded players", comment: "Settings home row summary.")
        case .language: String(localized: "App language and languages you read", comment: "Settings home row summary.")
        case .appearance: String(localized: "Theme, accent color, app icon", comment: "Settings home row summary.")
        case .accessibility: String(localized: "Motion, contrast, haptics, alt text", comment: "Settings home row summary.")
        case .helpAbout: String(localized: "Contact support, legal, licenses", comment: "Settings home row summary.")
        case .supportCatbird: String(localized: "Leave an optional tip to support Catbird", comment: "Settings home row summary.")
        case .advanced: String(localized: "Servers, storage, troubleshooting", comment: "Settings home row summary.")
        default: ""
        }
    }
}

/// Registers Settings destinations on the Settings sheet's own stack; an embedded home relies on its host stack's registration.
private struct SettingsTargetDestinations: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if isEnabled {
            content.navigationDestination(for: SettingsTarget.self) { target in
                SettingsDestinationView(target: target)
            }
        } else {
            content
        }
    }
}

// MARK: - Bundle Extension

extension Bundle {
  var appVersionString: String {
    let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    let build = infoDictionary?["CFBundleVersion"] as? String ?? "1"
    return "\(version) (\(build))"
  }
}

// MARK: - Previews

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    SettingsView()
  }
}
#endif
