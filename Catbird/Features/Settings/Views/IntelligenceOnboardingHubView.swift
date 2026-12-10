import Petrel
import SwiftUI

/// Settings hub for finding communities: browse topics and groups of people on Bluesky,
/// preview their posts, and pick feeds and accounts to follow.
struct IntelligenceOnboardingHubView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var theme

  var initialFocus: SettingsControlID?

  @State private var activeSceneSession: SceneRerunSession?
  @State private var isShowingFeedStorefront = false
  @State private var isShowingCreateSmartFilter = false
  @State private var smartFilterRules: [FeedFilterRule] = []
  @State private var interests: [String] = []
  @State private var interestsLoaded = false
  @State private var interestsLoadError: String?

  private struct SceneRerunSession: Identifiable {
    let id = UUID()
    let entryPoint: SceneOnboardingViewModel.EntryPoint
  }

  private var hiddenRepostAccountCount: Int {
    appState.feedFilterSettings.mutedRepostAuthorDIDs.count
  }

  private var activeSmartFilterCount: Int {
    smartFilterRules.filter(\.isEnabled).count
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus, isReady: interestsLoaded || interestsLoadError != nil) {
      SettingsScopeSection()

      Section {
        VStack(alignment: .leading, spacing: Space.sm) {
          Label("Find Communities", systemImage: "sparkles")
            .appFont(AppTextRole.headline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
          Text("Browse topics and groups of people on Bluesky, preview their posts, and choose feeds and accounts to follow.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Space.xs)
      }

      if let interestsLoadError {
        Section {
          CatbirdNotice(
            tone: .danger,
            title: Text("Couldn’t Load Your Interests"),
            message: Text(interestsLoadError),
            actionTitle: Text("Try Again")
          ) {
            Task { await loadInterests() }
          }
        }
      }

      Section {
        Button {
          activeSceneSession = SceneRerunSession(entryPoint: .explorer)
        } label: {
          SettingsNavigationRow(
            title: "Browse Topics and Groups",
            summary: "Search topics and preview posts from groups of people before you follow",
            systemImage: "safari.fill",
            family: .feeds
          )
        }
        .disabled(!interestsLoaded)
        .settingsControl(.init(rawValue: "intel.sceneExplorer"))
        .accessibilityIdentifier("settings.intel.sceneExplorer")

        Button {
          activeSceneSession = SceneRerunSession(entryPoint: .lineup)
        } label: {
          SettingsNavigationRow(
            title: "Pick Feeds and Accounts",
            summary: "Add feeds to your home bar and choose accounts to follow",
            systemImage: "person.3.sequence.fill",
            family: .feeds
          )
        }
        .disabled(!interestsLoaded)
        .settingsControl(.init(rawValue: "intel.startingLineup"))
        .accessibilityIdentifier("settings.intel.startingLineup")

        Button {
          activeSceneSession = SceneRerunSession(entryPoint: .quickCalibrate)
        } label: {
          SettingsNavigationRow(
            title: "Tune Your Feed",
            summary: "Set daily post pace, auto-hide reposts from heavy sharers when following new accounts, and compare topics",
            systemImage: "slider.horizontal.3",
            family: .feeds
          )
        }
        .disabled(!interestsLoaded)
        .settingsControl(.init(rawValue: "intel.tasteCalibration"))
        .accessibilityIdentifier("settings.intel.tasteCalibration")

        Button {
          isShowingFeedStorefront = true
        } label: {
          SettingsNavigationRow(
            title: "Browse Feed Directory",
            summary: "Search public feeds and preview their posts",
            systemImage: "square.grid.2x2.fill",
            family: .feeds
          )
        }
        .settingsControl(.init(rawValue: "intel.feedStorefront"))
        .accessibilityIdentifier("settings.intel.feedStorefront")
      } header: {
        Text("Topics, Feeds & Groups")
      } footer: {
        if !interestsLoaded && interestsLoadError == nil {
          Text("Loading your interests…")
        } else {
          Text("Tune Your Feed sets pace and repost defaults when adding new accounts. It only changes your account once you save at the end.")
        }
      }

      Section {
        NavigationLink {
          OriginalsOnlyAccountsView()
        } label: {
          HStack(alignment: .center, spacing: Space.sm) {
            SettingsNavigationRow(
              title: "Repost Filter (Hidden Reposts)",
              summary: hiddenRepostAccountCount == 0
                ? String(localized: "Hides reposts from chosen accounts while keeping their original posts", comment: "Summary when Hidden Reposts has no accounts configured")
                : String(localized: "Hiding reposts from \(hiddenRepostAccountCount) \(hiddenRepostAccountCount == 1 ? "account" : "accounts") while keeping original posts", comment: "Summary showing count of accounts with hidden reposts"),
              systemImage: "arrow.2.squarepath",
              family: .feeds
            )
            Spacer(minLength: Space.xs)
            CatbirdBadge(
              hiddenRepostAccountCount > 0
                ? Text("Active · \(hiddenRepostAccountCount)", comment: "Badge showing Hidden Reposts is active with count.")
                : Text("Off", comment: "Badge showing Hidden Reposts has no active accounts."),
              tone: hiddenRepostAccountCount > 0 ? .success : .neutral
            )
          }
        }
        .accessibilityIdentifier("settings.intel.hiddenRepostsStatus")

        NavigationLink {
          SmartFiltersManagementView()
        } label: {
          HStack(alignment: .center, spacing: Space.sm) {
            SettingsNavigationRow(
              title: "Smart Filters",
              summary: smartFiltersSummary,
              systemImage: "line.3.horizontal.decrease.circle",
              family: .feeds
            )
            Spacer(minLength: Space.xs)
            CatbirdBadge(
              smartFiltersBadgeText,
              tone: smartFiltersBadgeTone
            )
          }
        }
        .accessibilityIdentifier("settings.intel.smartFiltersStatus")

        Button {
          isShowingCreateSmartFilter = true
        } label: {
          HStack(spacing: Space.sm) {
            Image(systemName: "plus.circle.fill")
              .catbirdSymbol(.compact)
              .foregroundStyle(theme.accentChrome)
            Text("Create Smart Filter")
              .appFont(AppTextRole.body.weight(.medium))
              .foregroundStyle(theme.accentText)
          }
          .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.intel.createSmartFilter")
      } header: {
        Text("Active Home Feed Controls")
      } footer: {
        Text("Hidden Reposts and Smart Filters run locally on this device and filter your Home feed immediately while enabled.")
      }
    }
    .navigationTitle("Find Communities")
    .modifier(HubInlineToolbarTitleModifier())
    .task(id: appState.userDID) {
      await loadInterests()
      await loadSmartFilters()
    }
    .onReceive(NotificationCenter.default.publisher(for: .smartFiltersDidChange)) { notification in
      if let changedDID = notification.object as? String, changedDID != appState.userDID {
        return
      }
      Task { await loadSmartFilters() }
    }
    .sheet(item: $activeSceneSession) { session in
      NavigationStack {
        SceneIntelligenceOnboardingView(
          mode: .tuneExistingFeed,
          entryPoint: session.entryPoint,
          selectedInterests: interests,
          onComplete: {
            activeSceneSession = nil
          },
          onSkip: {
            activeSceneSession = nil
          }
        )
        .catbirdSheetToolbar(
          cancelTitle: "Close",
          onCancel: { activeSceneSession = nil }
        )
      }
      .catbirdSheetChrome(detents: [.large])
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
    }
    .sheet(isPresented: $isShowingFeedStorefront) {
      AddFeedSheet()
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
    }
    .sheet(isPresented: $isShowingCreateSmartFilter) {
      SmartFilterEditorSheet(
        targetActorDID: appState.userDID,
        actorName: String(localized: "All accounts in Home", comment: "Default Home-wide scope when creating a Smart Filter from Settings"),
        allowsTargetSelection: true,
        onSaved: { _ in
          Task { await loadSmartFilters() }
        }
      )
      .environment(appState)
    }
  }

  private var smartFiltersSummary: String {
    if !IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled {
      return String(localized: "Currently disabled on this device", comment: "Summary when Smart Filters feature flag is off")
    }
    if smartFilterRules.isEmpty {
      return String(localized: "Hide or collapse replies, reposts, quotes, topics, or tones in Home", comment: "Summary when user has no Smart Filters yet")
    }
    if activeSmartFilterCount == 0 {
      return String(localized: "\(smartFilterRules.count) saved \(smartFilterRules.count == 1 ? "rule" : "rules"), all paused", comment: "Summary when all Smart Filter rules are paused")
    }
    return String(localized: "\(activeSmartFilterCount) of \(smartFilterRules.count) \(smartFilterRules.count == 1 ? "rule" : "rules") actively filtering Home", comment: "Summary when Smart Filters are actively filtering Home")
  }

  private var smartFiltersBadgeText: Text {
    if !IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled {
      return Text("Off", comment: "Badge when Smart Filters are disabled")
    }
    if activeSmartFilterCount > 0 {
      return Text("Active · \(activeSmartFilterCount)", comment: "Badge when Smart Filters are active with enabled count")
    }
    if !smartFilterRules.isEmpty {
      return Text("Paused", comment: "Badge when Smart Filters exist but are all paused")
    }
    return Text("None", comment: "Badge when no Smart Filters exist")
  }

  private var smartFiltersBadgeTone: CatbirdTone {
    if !IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled { return .warning }
    return activeSmartFilterCount > 0 ? .success : .neutral
  }

  @MainActor
  private func loadSmartFilters() async {
    smartFilterRules = await SmartFilterRuleStore.shared.rules(for: appState.userDID)
  }

  @MainActor
  private func loadInterests() async {
    interestsLoadError = nil
    do {
      let prefs = try await appState.preferencesManager.getPreferences()
      guard !Task.isCancelled else { return }
      interests = prefs.interests
      interestsLoaded = true
    } catch {
      guard !Task.isCancelled else { return }
      interestsLoaded = false
      interestsLoadError = UserFacingError.message(for: error, action: "load your interests")
        ?? String(localized: "Couldn’t load your interests. Try again.", comment: "Find Communities interests load error")
    }
  }
}

private struct HubInlineToolbarTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
