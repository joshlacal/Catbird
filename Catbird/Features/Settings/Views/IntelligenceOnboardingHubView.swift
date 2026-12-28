import SwiftUI

/// The Settings form and its search results must name the same three actions.
enum CommunitySettingsDestination: String, CaseIterable, Identifiable {
  case communities = "intel.sceneExplorer"
  case feeds = "intel.feedStorefront"
  case suggestions = "intel.startingLineup"

  var id: Self { self }
  var control: SettingsControlID { SettingsControlID(rawValue: rawValue) }

  var title: String {
    switch self {
    case .communities: String(localized: "Browse communities")
    case .feeds: String(localized: "Discover Feeds")
    case .suggestions: String(localized: "Find feeds and people")
    }
  }

  private var aliases: [String] {
    switch self {
    case .communities: ["communities", "topics", "scene explorer", "saved communities", "shortcuts", "public posts"]
    case .feeds: ["feed directory", "feed storefront", "find feeds"]
    case .suggestions:
      ["onboarding", "suggestions", "choose communities", "follow people", "pin feeds", "pick feeds and accounts"]
    }
  }

  func entry(scope: String) -> SettingsSearchEntry {
    SettingsSearchEntry(
      title: title,
      breadcrumb: "\(SettingsScreenID.feedsDiscovery.title) › \(SettingsScreenID.intelligenceOnboarding.title)",
      scope: scope, aliases: aliases, target: SettingsTarget(screen: .intelligenceOnboarding, control: control)
    )
  }
}

/// Browsing the catalog, requesting setup suggestions and searching for an
/// individual feed are distinct destinations. None requires a preferences fetch.
struct IntelligenceOnboardingHubView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext

  var initialFocus: SettingsControlID?
  @State private var destination: Destination?

  private typealias Destination = CommunitySettingsDestination

  private var focusedControl: SettingsControlID? {
    // Previously indexed setup links all open the same community chooser.
    if initialFocus?.rawValue == "intel.tasteCalibration" {
      return Destination.suggestions.control
    }
    return initialFocus
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: focusedControl) {
      SettingsScopeSection(
        explanation:
          "Communities bring together public Bluesky posts about a topic. You can read without joining anything."
      )

      Section {
        Button {
          destination = .communities
        } label: {
          SettingsNavigationRow(
            localizedTitle: Destination.communities.title,
            summary: "Read public posts and save private shortcuts on this device",
            systemImage: "person.3.fill",
            family: .feeds
          )
        }
        .settingsControl(Destination.communities.control)
        .accessibilityIdentifier("settings.intel.browseCommunities")

        Button {
          destination = .feeds
        } label: {
          SettingsNavigationRow(
            localizedTitle: Destination.feeds.title,
            summary: "Search for individual feeds and preview their posts",
            systemImage: "square.grid.2x2.fill",
            family: .feeds
          )
        }
        .settingsControl(Destination.feeds.control)
        .accessibilityIdentifier("settings.intel.feedStorefront")
      }

      Section {
        Button {
          destination = .suggestions
        } label: {
          SettingsNavigationRow(
            localizedTitle: Destination.suggestions.title,
            summary: "Choose communities, then review feeds to pin and people to follow",
            systemImage: "person.badge.plus",
            family: .feeds
          )
        }
        .settingsControl(Destination.suggestions.control)
        .accessibilityIdentifier("settings.intel.startingLineup")
      } header: {
        Text("Suggestions")
      } footer: {
        Text(CommunitySetupCopy.followLookup)
      }

      CommunityExampleResetSection()
    }
    .navigationTitle("Find Communities")
    .modifier(HubInlineToolbarTitleModifier())
    .onChange(of: appState.userDID) { _, _ in destination = nil }
    .sheet(item: $destination) { target in
      Group {
        if appState.ageAccess.allows(.generalContent) {
          sheet(for: target)
        } else {
          // Keep Close accessible while the protected destination is withheld.
          NavigationStack {
            PlatformAgeProtectedContent(operation: .generalContent) { EmptyView() }
              .catbirdSheetToolbar(cancelTitle: "Close", onCancel: { destination = nil })
          }
        }
      }
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
    }
  }

  @ViewBuilder
  private func sheet(for target: Destination) -> some View {
    switch target {
    case .communities:
      SettingsCommunityBrowser()
        .id(appState.userDID)
        .catbirdSheetChrome(detents: [.large])
    case .suggestions:
      NavigationStack {
        SceneIntelligenceOnboardingView(
          mode: .tuneExistingFeed,
          onComplete: { destination = nil },
          onSkip: { destination = nil }
        )
        .catbirdSheetToolbar(cancelTitle: "Close", onCancel: { destination = nil })
      }
      .catbirdSheetChrome(detents: [.large])
    case .feeds:
      AddFeedSheet()
    }
  }
}

private struct SettingsCommunityBrowser: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  // periphery:ignore - bound via projected value in SwiftUI view body.
  @State private var path = CatbirdNavigationPath()

  var body: some View {
    NavigationStack(path: $path) {
      NavigationHandler.viewForDestination(.communities(), path: $path, appState: appState)
        .modifier(CatbirdRouteDestinationModifier(appState: appState, path: $path))
        .catbirdSheetToolbar(cancelTitle: "Close", onCancel: { dismiss() })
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
