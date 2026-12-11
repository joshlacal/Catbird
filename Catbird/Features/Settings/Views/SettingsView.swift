import SwiftUI
import Petrel

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.dismiss) private var dismiss
    @State private var draftGuard = SettingsDraftGuard()
    @State private var path: [SettingsTarget] = []
    @State private var searchQuery = ""
    @State private var profile: AppBskyActorDefs.ProfileViewDetailed?
    @State private var profileError: String?
    @State private var isLoadingProfile = false
    @State private var showingAccounts = false
    @State private var showingDeparture = false
    @State private var departure: Departure?
    @State private var pendingAccountRevision: UInt64?
    @State private var pendingAccountDID: String?
    @State private var resolvingDeparture = false
    @State private var departureError: String?
    /// The account whose settings were last loaded; a change of account resets navigation.
    @State private var loadedDID: String?
    private enum Departure { case close, accounts, profile }
    /// True when pushed onto an existing navigation stack (a settings link opened in a tab) rather than presented as its own sheet.
    let isEmbedded: Bool
    private let supportStore: SupportTipStore

    /// Opens Settings at `initialTarget` (used by bsky.app/settings links); `nil` opens the home list.
    @MainActor init(initialTarget: SettingsTarget? = nil, isEmbedded: Bool = false, supportStore: SupportTipStore? = nil) {
        self.isEmbedded = isEmbedded
        self.supportStore = supportStore ?? .shared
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
                .interactiveDismissDisabled(appState.appSettings.hasPendingChanges || draftGuard.hasChanges || resolvingDeparture)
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
                                SettingsNavigationRow(title: entry.title, summary: resultSummary(entry), systemImage: symbol(for: entry.target.screen), family: family(for: entry.target.screen))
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
                        .disabled(resolvingDeparture)
                }
            }
        }
        .sheet(isPresented: $showingAccounts) {
            AccountSwitcherView()
                .environment(AppStateManager.shared)
                .environment(sceneContext)
        }
        .confirmationDialog("Unsaved Settings", isPresented: $showingDeparture, titleVisibility: .visible) {
            Button("Save") { resolveDeparture(save: true) }
            Button("Discard Changes", role: .destructive) { resolveDeparture(save: false) }
            Button("Stay", role: .cancel) { departure = nil; pendingAccountDID = nil }
        } message: { Text("Save or discard changes for this account before leaving Settings or choosing another account.") }
        .alert("Settings Couldn’t Be Saved", isPresented: Binding(get: { departureError != nil }, set: { if !$0 { departureError = nil } })) {
            Button("OK", role: .cancel) { departureError = nil }
        } message: { Text(departureError ?? "") }
        .task(id: appState.userDID) {
            // Keep a deep-linked starting screen on first load; reset only when the account changes.
            if loadedDID != nil, loadedDID != appState.userDID { path = [] }
            loadedDID = appState.userDID
            profile = nil
            profileError = nil
            await loadProfile(for: appState.userDID)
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
                    if isLoadingProfile && handle == nil { Text("Loading account…").appFont(AppTextRole.caption).foregroundStyle(Color.secondary) }
                    if let profileError { Text(profileError).appFont(AppTextRole.caption).foregroundStyle(Color.secondary) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").appFont(AppTextRole.footnote).fontWeight(.semibold).foregroundStyle(Color(platformColor: PlatformColor.platformTertiaryLabel)).accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("settings.accountSwitcher")
        .accessibilityElement(children: .combine)
    }
    @MainActor private func loadProfile(for did: String) async {
        let revision = AppStateManager.shared.settingsAccountContextRevision
        guard SettingsAccountBoundary.isCurrent(did, revision: revision),
              let client = appState.atProtoClient else { return }
        isLoadingProfile = true
        defer { if SettingsAccountBoundary.isCurrent(did, revision: revision) { isLoadingProfile = false } }
        do {
            let originatingAppState = appState
            try await originatingAppState.performSettingsAccountOperation {
                try Task.checkCancellation()
                let parameters = try AppBskyActorGetProfile.Parameters(actor: ATIdentifier(string: did))
                let (_, fetched) = try await client.app.bsky.actor.getProfile(input: parameters)
                try Task.checkCancellation()
                guard appState.userDID == did, SettingsAccountBoundary.isCurrent(did, revision: revision) else { return }
                profile = fetched
                if let fetched {
                    AppStateManager.shared.authentication.cacheProfileData(for: did, handle: fetched.handle.description, displayName: fetched.displayName, avatarURL: fetched.finalAvatarURL())
                }
            }
        } catch is CancellationError { }
        catch {
            guard appState.userDID == did, SettingsAccountBoundary.isCurrent(did, revision: revision) else { return }
            profileError = String(localized: "Couldn’t refresh account details.", comment: "Error caption when loading account profile in Settings fails.")
        }
    }

    private func requestDeparture(_ action: Departure) {
        pendingAccountRevision = AppStateManager.shared.settingsAccountContextRevision
        if draftGuard.hasChanges, let did = draftGuard.accountDID {
            pendingAccountDID = did
            departure = action
            showingDeparture = true
        } else if let pending = appState.appSettings.pendingChangesSummary {
            pendingAccountDID = pending.accountDID
            departure = action
            showingDeparture = true
        } else { completeDeparture(action) }
    }
    private func resolveDeparture(save: Bool) {
        guard let did = pendingAccountDID, let revision = pendingAccountRevision, let action = departure, SettingsAccountBoundary.isCurrent(did, revision: revision) else { return }
        departure = nil
        showingDeparture = false
        resolvingDeparture = true
        Task { @MainActor in
            if draftGuard.hasChanges {
                guard draftGuard.accountDID == did, let resolve = draftGuard.resolve, await resolve(save) else {
                    resolvingDeparture = false
                    departureError = String(localized: "The staged changes could not be saved. Stay in Settings and review them.", comment: "Error alert message when staged settings changes fail to save before leaving.")
                    return
                }
            }
            guard appState.userDID == did, SettingsAccountBoundary.isCurrent(did, revision: revision) else {
                resolvingDeparture = false
                departureError = String(localized: "The originating account has changed. Review the current account before leaving.", comment: "Error alert message when the active account changed while resolving settings.")
                return
            }
            guard appState.appSettings.hasPendingChanges else {
                resolvingDeparture = false
                pendingAccountDID = nil
                completeDeparture(action)
                return
            }
            let result = await appState.appSettings.resolvePendingChanges(for: did, decision: save ? .save : .discard)
            resolvingDeparture = false
            pendingAccountDID = nil
            switch result {
            case .resolved: completeDeparture(action)
            case .saveFailed: departureError = String(localized: "Your changes are still pending. Try saving again or discard them to continue.", comment: "Error alert message when pending settings changes fail to save.")
            case .accountChanged, .unavailable: departureError = String(localized: "The originating account is no longer available. Stay in Settings and review the current account.", comment: "Error alert message when the originating account becomes unavailable.")
            }
        }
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
    private func resultSummary(_ entry: SettingsSearchEntry) -> String {
        let location = "\(entry.breadcrumb) · \(entry.scope)"
        guard let value = confirmedValue(for: entry.target) else { return location }
        return "\(location) · \(value)"
    }
    private func confirmedValue(for target: SettingsTarget) -> String? {
        let onLabel = String(localized: "On", comment: "Toggle state value shown in Settings search results.")
        let offLabel = String(localized: "Off", comment: "Toggle state value shown in Settings search results.")
        guard let id = target.control?.rawValue else { return target.screen == .notifications ? appState.notificationManager.settingsSummary : nil }
        if id == "account.appLock" { return AppStateManager.shared.appLock.isEnabled ? onLabel : offLabel }
        guard appState.appSettings.persistenceState == .ready else { return nil }
        let settings = appState.appSettings
        switch id {
        case "media.autoplayVideos": return settings.autoplayVideos ? onLabel : offLabel
        case "appearance.theme":
            switch settings.theme {
            case "system": return String(localized: "Follow System", comment: "Theme setting value.")
            case "light": return String(localized: "Light", comment: "Theme setting value.")
            case "dark": return String(localized: "Dark", comment: "Theme setting value.")
            default: return settings.theme.localizedCapitalized
            }
        case "text.fontSize":
            switch settings.fontSize {
            case "small": return String(localized: "Small", comment: "Font size setting value.")
            case "default": return String(localized: "Default", comment: "Font size setting value.")
            case "large": return String(localized: "Large", comment: "Font size setting value.")
            case "extraLarge": return String(localized: "Extra Large", comment: "Font size setting value.")
            default: return settings.fontSize.localizedCapitalized
            }
        case "accessibility.altText": return settings.requireAltText ? onLabel : offLabel
        case "accessibility.reduceMotion": return settings.effectiveReduceMotion ? onLabel : offLabel
        case "accessibility.increaseContrast": return settings.effectiveIncreaseContrast ? onLabel : offLabel
        case "accessibility.boldText": return settings.effectiveBoldText ? onLabel : offLabel
        case "languages.hideOtherLanguages": return (settings.hideNonPreferredLanguages || appState.feedFilterSettings.isFilterEnabled(name: "Filter by Language")) ? onLabel : offLabel
        case "privacy.attribution": return settings.enableViaAttribution ? onLabel : offLabel
        default: return nil
        }
    }
    @ViewBuilder private func homeRow(for screen: SettingsScreenID) -> some View {
        if screen == .moderation {
            NavigationLink(value: SettingsTarget(screen: screen)) {
                HStack {
                    SettingsNavigationRow(title: screen.title, summary: summary(for: screen), systemImage: symbol(for: screen), family: family(for: screen))
                    Spacer(minLength: 0)
                    ModerationInboxUnreadBadge()
                }
            }
        } else if screen == .supportCatbird && supportStore.isSupporter {
            NavigationLink(value: SettingsTarget(screen: screen)) {
                HStack(spacing: Space.sm) {
                    SettingsNavigationRow(title: screen.title, summary: summary(for: screen), systemImage: symbol(for: screen), family: family(for: screen))
                    Spacer(minLength: 0)
                    CatbirdBadge("Supporter", systemImage: "heart.fill", tone: .accent)
                        .accessibilityIdentifier("settings.supporterBadge")
                }
            }
        } else {
            SettingsLink(screen: screen, summary: summary(for: screen), systemImage: symbol(for: screen), family: family(for: screen))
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

    private func symbol(for screen: SettingsScreenID) -> String {
        if screen == .messages { return "bubble.left.and.bubble.right" }
        if screen == .askCatbird { return "sparkles" }
        if screen == .supportCatbird { return "heart.fill" }
        return switch family(for: screen) {
        case .account: "person.fill"
        case .privacy: "hand.raised.fill"
        case .notifications: "bell.fill"
        case .feeds: "rectangle.stack.fill"
        case .moderation: "shield.fill"
        case .media: "play.rectangle.fill"
        case .language: "character.bubble.fill"
        case .appearance: "paintbrush.fill"
        case .accessibility: "accessibility"
        case .support: "questionmark.circle.fill"
        case .advanced: "gearshape.2.fill"
        }
    }
    private func family(for screen: SettingsScreenID) -> SettingsIconFamily {
        switch screen {
        case .accountSecurity, .accountDetails, .automationLabel: .account
        case .privacyInteractions, .visibility, .activityPrivacy, .messages, .defaultPostInteractions: .privacy
        case .notifications, .activitySubscriptions: .notifications
        case .feedsDiscovery, .feedFiltering, .smartFilters, .threads, .discovery, .interests, .intelligenceOnboarding, .originalsOnlyAccounts, .feedLibrary, .verification, .askCatbird: .feeds
        case .moderation, .moderationInbox, .moderationInboxNotifications, .labelers, .mutedAccounts, .mutedThreads, .blockedAccounts: .moderation
        case .mediaLinks, .externalMedia: .media
        case .language: .language
        case .appearance, .appIcon: .appearance
        case .accessibility, .textReadability: .accessibility
        case .helpAbout, .supportCatbird, .help, .blueskyHelpCenter, .about, .licenses, .home: .support
        case .advanced, .providers, .troubleshooting, .systemLogs, .cache: .advanced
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
