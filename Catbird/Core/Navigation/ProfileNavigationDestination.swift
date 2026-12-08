import Foundation
import SwiftUI

/// Navigation destinations specific to the Profile feature
enum ProfileNavigationDestination: Hashable {
  /// A More section. `viewModel` is the view model of the profile screen that opened it, which
  /// the section reuses instead of loading the profile again; see `section(_:of:)`.
  case section(ProfileTab, did: String, viewModel: ProfileViewModel?)
  case followers(String)
  case following(String)
  case knownFollowers(String)

  /// The `tab` section of the profile `viewModel` shows. The view model travels in the value
  /// because SwiftUI can build the destination from a short-lived copy of the profile screen
  /// whose own view model was never built. Main-actor isolated because it reads the
  /// view model's profile.
  @MainActor
  static func section(_ tab: ProfileTab, of viewModel: ProfileViewModel) -> Self {
    .section(tab, did: viewModel.profile?.did.didString() ?? viewModel.userDID, viewModel: viewModel)
  }
}

/// Registers `ProfileNavigationDestination` routes on a `NavigationStack`.
/// Shared between `UnifiedProfileView` and the detail pane of `MainProfileTab`'s
/// `AdaptiveDetailNavigationStack` so Followers, Following, Known Followers, and
/// More sections resolve identically whether pushed in-place or beside the root.
struct ProfileNavigationDestinationModifier: ViewModifier {
  let appState: AppState
  let path: Binding<NavigationPath>

  func body(content: Content) -> some View {
    content.navigationDestination(for: ProfileNavigationDestination.self) { destination in
      switch destination {
      case .section(let tab, let did, let sectionViewModel):
        // The view model comes from the value, not this screen's slot: SwiftUI first builds
        // this destination from a short-lived copy of the profile screen whose slot is empty,
        // and the host keeps the view model its first init gets.
        ProfileSectionHostView(
          did: did, tab: tab, appState: appState, path: path,
          profileViewModel: sectionViewModel
        )
        .id("\(did)_\(tab.rawValue)")
        .modifier(CompactProfileComposeToolbar(profileDID: did, appState: appState))
      case .followers(let did):
        FollowersView(userDID: did, client: appState.atProtoClient, path: path)
          .id(did)
          .modifier(CompactProfileComposeToolbar(profileDID: did, appState: appState))
      case .following(let did):
        FollowingView(userDID: did, client: appState.atProtoClient, path: path)
          .id(did)
          .modifier(CompactProfileComposeToolbar(profileDID: did, appState: appState))
      case .knownFollowers(let did):
        KnownFollowersView(userDID: did, path: path)
          .id(did)
          .modifier(CompactProfileComposeToolbar(profileDID: did, appState: appState))
      }
    }
  }
}

extension EnvironmentValues {
  @Entry var compactProfileComposeAction: (@MainActor () -> Void)?
}

struct CompactProfileComposeToolbar: ViewModifier {
  let profileDID: String?
  let appState: AppState
  var isProfileTabRoot: Bool = false

  @Environment(\.compactProfileComposeAction) private var explicitCompose
  @Environment(\.mainComposeOverlayActions) private var overlayActions
  #if os(iOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  #endif

  #if os(iOS) && !targetEnvironment(macCatalyst)
  private var resolvedComposeAction: (@MainActor () -> Void)? {
    if let explicitCompose {
      return explicitCompose
    }
    // On Profile tab root, ProfileComposeOverlayHost renders the FAB with zoom transition,
    // so omit the redundant nav-bar compose button there. Keep it for pushed own-profile routes.
    guard !isProfileTabRoot, let overlayActions else { return nil }
    return { overlayActions.compose() }
  }
  #endif

  func body(content: Content) -> some View {
    #if os(iOS) && !targetEnvironment(macCatalyst)
    content.toolbar {
      if horizontalSizeClass == .compact, profileDID == appState.userDID,
        !appState.userDID.isEmpty, appState.ageAccess.allows(.generalContent),
        let compose = resolvedComposeAction {
        ToolbarItem(placement: .primaryAction) {
          // A plain glyph, like the profile's "…" menu: the bar supplies the
          // Liquid Glass, so a filled accent circle here doubles the chrome.
          Button {
            compose()
          } label: {
            Image(systemName: "square.and.pencil")
              .accessibilityLabel("New Post")
          }
        }
      }
    }
    #else
    content
    #endif
  }
}
