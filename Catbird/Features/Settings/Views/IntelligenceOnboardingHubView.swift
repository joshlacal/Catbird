import Petrel
import SwiftUI

/// Settings hub for browsing topic feeds, public Bluesky activity groups, repost mute controls,
/// and replaying onboarding setup.
struct IntelligenceOnboardingHubView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var theme

  var initialFocus: SettingsControlID?

  @State private var activeSceneSession: SceneRerunSession?
  @State private var isShowingFeedStorefront = false
  @State private var isShowingWelcomeReplay = false
  @State private var confirmingReplayTips = false
  @State private var interests: [String] = []

  private struct SceneRerunSession: Identifiable {
    let id = UUID()
    let entryPoint: SceneOnboardingViewModel.EntryPoint
  }

  private var originalsOnlyCount: Int {
    appState.feedFilterSettings.mutedRepostAuthorDIDs.count
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus) {
      SettingsScopeSection()

      Section {
        VStack(alignment: .leading, spacing: Space.sm) {
          Label("Catbird Intelligence", systemImage: "sparkles")
            .appFont(AppTextRole.headline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
          Text("Pin topic feeds, browse public Bluesky activity groups, preview posts before following, or manage repost filters.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Space.xs)
      }

      Section {
        Button {
          activeSceneSession = SceneRerunSession(entryPoint: .explorer)
        } label: {
          SettingsNavigationRow(
            title: "Choose Topics & Groups",
            summary: "Search topics, pin topic feeds, and preview posts from public activity groups",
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
            title: "Feeds & Suggested Accounts",
            summary: "Pin feeds to your home bar and optionally select accounts to follow",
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
            title: "Feed Pace & Repost Filter",
            summary: "Adjust daily post volume, mute frequent reposters, or compare groups",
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
            summary: "Search public Bluesky feed generators with post previews",
            systemImage: "square.grid.2x2.fill",
            family: .feeds
          )
        }
        .settingsControl(.init(rawValue: "intel.feedStorefront"))
        .accessibilityIdentifier("settings.intel.feedStorefront")
      } header: {
        Text("Topics, Feeds & Groups")
      }

      Section {
        NavigationLink {
          OriginalsOnlyAccountsView()
        } label: {
          SettingsNavigationRow(
            title: "Muted-Repost Accounts",
            summary: originalsOnlyCount == 0
              ? String(localized: "No accounts currently have reposts muted", comment: "Summary when zero accounts have reposts muted.")
              : String(localized: "\(originalsOnlyCount) accounts have reposts hidden", comment: "Summary showing how many accounts have reposts hidden."),
            systemImage: "arrow.2.squarepath",
            family: .feeds
          )
        }
        .settingsControl(.init(rawValue: "intel.originalsOnly"))
        .accessibilityIdentifier("settings.intel.originalsOnly")
      } header: {
        Text("Repost Filter")
      }

      Section {
        Button {
          isShowingWelcomeReplay = true
        } label: {
          SettingsNavigationRow(
            title: "Rerun Welcome Setup Now",
            summary: "Open Profile, Choose Topics, and Feeds & Accounts setup",
            systemImage: "arrow.counterclockwise.circle.fill",
            family: .support
          )
        }
        .settingsControl(.init(rawValue: "intel.rerunWelcome"))
        .accessibilityIdentifier("settings.intel.rerunWelcome")

        Button {
          confirmingReplayTips = true
        } label: {
          SettingsNavigationRow(
            title: "Reset Tips & Onboarding on Next Launch",
            summary: "Clears TipKit tips and queues welcome setup on next launch",
            systemImage: "lightbulb",
            family: .support
          )
        }
        .accessibilityIdentifier("settings.intel.resetTips")
      } header: {
        Text("Welcome & Tips")
      }
    }
    .navigationTitle("Catbird Intelligence")
    .modifier(HubInlineToolbarTitleModifier())
    .task(id: appState.userDID) {
      if let prefs = try? await appState.preferencesManager.getPreferences() {
        interests = prefs.interests
      }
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
    .sheet(isPresented: $isShowingWelcomeReplay) {
      WelcomeOnboardingView(isReplay: true, initialStep: 0)
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
    }
    .confirmationDialog(
      "Reset Tips & Onboarding?",
      isPresented: $confirmingReplayTips,
      titleVisibility: .visible
    ) {
      Button("Reset for Next Launch") {
        appState.onboardingManager.resetAllOnboarding(for: appState.userDID)
        appState.toastManager.show(ToastItem(
          message: String(
            localized: "Onboarding and tips will appear again the next time you open Catbird.",
            comment: "Toast shown after resetting onboarding and tips."
          ),
          icon: "sparkles"
        ))
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Welcome onboarding for this account and Catbird tips on this device will appear again the next time you open Catbird.")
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
