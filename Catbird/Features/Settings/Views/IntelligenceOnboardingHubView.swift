import Petrel
import SwiftUI

/// Central Settings hub for running and rerunning Catbird Intelligence features on demand:
/// Unified Topic & Scene Explorer, Optional Taste & Pace Tuning, Tailored Feed + Voice Setup,
/// Feed Storefront, Originals-Only repost management, and Welcome Onboarding replay.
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
          Text("Add topic feeds, explore live communities, fine-tune daily feed pace, or refresh your curated voices anytime.")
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
            title: "Explore Topics & Communities",
            summary: "Search any topic, pin Catbird Topic Feeds, and browse 1,000+ live communities",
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
            title: "Build Feeds & Compact Lineup",
            summary: "Pin topic feeds and review up to 3 top voices per scene",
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
            title: "Fine-Tune Taste & Feed Pace",
            summary: "Adjust daily posting pace, Smart Repost Tamer, and optional taste comparisons",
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
            title: "Browse Feed Storefront",
            summary: "Scan popular, follow-liked, and categorized feeds with live post previews",
            systemImage: "square.grid.2x2.fill",
            family: .feeds
          )
        }
        .settingsControl(.init(rawValue: "intel.feedStorefront"))
        .accessibilityIdentifier("settings.intel.feedStorefront")
      } header: {
        Text("Topics, Feeds & Communities")
      }

      Section {
        NavigationLink {
          OriginalsOnlyAccountsView()
        } label: {
          SettingsNavigationRow(
            title: "Originals-Only Accounts",
            summary: originalsOnlyCount == 0
              ? String(localized: "No accounts currently muted for reposts", comment: "Summary when zero accounts are muted for reposts.")
              : String(localized: "\(originalsOnlyCount) accounts have reposts hidden", comment: "Summary showing how many accounts have reposts hidden in Originals-Only mode."),
            systemImage: "arrow.2.squarepath",
            family: .feeds
          )
        }
        .settingsControl(.init(rawValue: "intel.originalsOnly"))
        .accessibilityIdentifier("settings.intel.originalsOnly")
      } header: {
        Text("Active Repost Tamer")
      }

      Section {
        Button {
          isShowingWelcomeReplay = true
        } label: {
          SettingsNavigationRow(
            title: "Rerun Welcome Setup Now",
            summary: "Walk through Profile, Unified Topics & Scenes, and Tailored Feeds + Voices",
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
            summary: "Clears TipKit tips and queues welcome onboarding on next launch",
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
