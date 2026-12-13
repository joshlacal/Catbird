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
  @State private var interests: [String] = []
  @State private var interestsLoaded = false
  @State private var interestsLoadError: String?

  private struct SceneRerunSession: Identifiable {
    let id = UUID()
    let entryPoint: SceneOnboardingViewModel.EntryPoint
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
          Text("Tune Your Feed sets pace and repost defaults when adding new accounts. It only changes your account once you save at the end. To manage Smart Filters or Hidden Reposts, open Feeds.")
        }
      }
    }
    .navigationTitle("Find Communities")
    .modifier(HubInlineToolbarTitleModifier())
    .task(id: appState.userDID) {
      await loadInterests()
    }
    .sheet(item: $activeSceneSession) { session in
      NavigationStack {
        SceneIntelligenceOnboardingView(
          mode: .tuneExistingFeed,
          entryPoint: session.entryPoint,
          selectedInterests: interestsLoaded ? interests : nil,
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
