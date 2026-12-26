#if os(iOS)
  import Observation
  import SwiftData
  import SwiftUI
  import UIKit

  /// Observable bridge mirroring `ProfileViewController` navigation chrome into SwiftUI
  /// when hosted inside a SwiftUI `NavigationStack` (such as `AddFeedSheet`, `MessageRequestsScreen`,
  /// or modal sheets).
  @MainActor
  @Observable
  final class ProfileScreenSwiftUIChromeState {
    var inlineTitle: String?
    var isHeaderScrolledPast = false
    var loadedProfileDID: String?
    var menuDescriptor: ProfileMenuDescriptor?
    weak var controller: ProfileViewController?

    func sync(from controller: ProfileViewController) {
      self.controller = controller
      let nextTitle = controller.resolvedInlineTitle
      if self.inlineTitle != nextTitle {
        self.inlineTitle = nextTitle
      }
      let nextScrolledPast = controller.isHeaderScrolledPast
      if self.isHeaderScrolledPast != nextScrolledPast {
        self.isHeaderScrolledPast = nextScrolledPast
      }
      let nextProfileDID = controller.loadedProfile?.did.didString()
      if self.loadedProfileDID != nextProfileDID {
        self.loadedProfileDID = nextProfileDID
      }
      let nextDescriptor = controller.swiftUIMenuDescriptor()
      if self.menuDescriptor != nextDescriptor {
        self.menuDescriptor = nextDescriptor
      }
    }

    func handleMenuAction(_ actionID: ProfileMenuActionID) {
      guard let controller = self.controller else { return }
      controller.handleProfileMenuAction(actionID, profile: controller.loadedProfile)
    }
  }

  /// SwiftUI wrapper around `ProfileViewController` for iOS SwiftUI `NavigationStack`
  /// entry points (such as `AddFeedSheet`, `MessageRequestsScreen`, and UI fixtures).
  /// Mirrors the controller's inline title and `ProfileMenuDescriptor` overflow menu into
  /// SwiftUI navigation chrome because UIKit child `navigationItem` updates are ignored
  /// inside SwiftUI's `NavigationStack`.
  struct ProfileScreenRepresentable: View {
    let did: String?
    let appState: AppState
    @Binding var path: CatbirdNavigationPath

    @State private var chrome = ProfileScreenSwiftUIChromeState()

    var body: some View {
      ProfileControllerRepresentable(
        did: self.did,
        appState: self.appState,
        path: self.$path,
        chrome: self.chrome
      )
      .navigationTitle("")
      .toolbarTitleDisplayMode(.inline)
      .toolbarBackground(self.chrome.isHeaderScrolledPast ? .visible : .hidden, for: .automatic)
      .modifier(ProfileNavigationDestinationModifier(appState: self.appState, path: self.$path))
      .modifier(
        CompactProfileComposeToolbar(
          profileDID: self.chrome.loadedProfileDID ?? self.did ?? self.appState.userDID,
          appState: self.appState,
          isProfileTabRoot: false
        )
      )
      .toolbar {
        if let title = self.chrome.inlineTitle {
          ProfileToolbarTitle(
            isVisible: self.chrome.isHeaderScrolledPast,
            title: Text(title)
              .appFont(AppTextRole.inlineNavigationTitle)
              .lineLimit(1)
          )
        }
        if let descriptor = self.chrome.menuDescriptor {
          ToolbarItem(placement: .primaryAction) {
            Menu {
              ProfileMenuContent(descriptor: descriptor) { actionID in
                self.chrome.handleMenuAction(actionID)
              }
            } label: {
              Image(systemName: "ellipsis")
                .accessibilityLabel(
                  String(
                    localized: "More Options",
                    comment: "Accessibility label for profile overflow menu."
                  )
                )
            }
          }
        }
      }
    }
  }

  private struct ProfileControllerRepresentable: UIViewControllerRepresentable {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.platformAgePresenter) private var platformAgePresenter
    @Environment(\.composerTransitionNamespace) private var composerTransitionNamespace
    @Environment(SceneNavigationContext.self) private var sceneContext

    let did: String?
    let appState: AppState
    @Binding var path: CatbirdNavigationPath
    let chrome: ProfileScreenSwiftUIChromeState

    func makeUIViewController(context: Context) -> ProfileViewController {
      let shellEnv = CatbirdShellEnvironment()
      shellEnv.update(
        from: context.environment,
        modelContext: self.modelContext,
        composeOverlayActions: MainComposeOverlayActions(),
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace
      )
      let controller = ProfileViewController(
        did: self.did,
        isProfileTabRoot: false,
        appState: self.appState,
        appStateManager: AppStateManager.shared,
        sceneContext: self.sceneContext,
        shellEnvironment: shellEnv,
        pathBinding: self.$path
      )
      let chromeBridge = self.chrome
      controller.onNavigationChromeChange = { [weak chromeBridge] updatedController in
        Task { @MainActor [weak chromeBridge, weak updatedController] in
          guard let chromeBridge, let updatedController else { return }
          chromeBridge.sync(from: updatedController)
        }
      }
      Task { @MainActor [weak chromeBridge, weak controller] in
        guard let chromeBridge, let controller else { return }
        chromeBridge.sync(from: controller)
      }
      return controller
    }

    func updateUIViewController(_ uiViewController: ProfileViewController, context: Context) {
      uiViewController.shellEnvironment.update(
        from: context.environment,
        modelContext: self.modelContext,
        composeOverlayActions: uiViewController.shellEnvironment.composeOverlayActions,
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace
      )
    }
  }
#endif
