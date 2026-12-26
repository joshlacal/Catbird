#if os(iOS)
  import Observation
  import Petrel
  import SwiftData
  import SwiftUI
  import UIKit

  /// Observable bridge mirroring `FeedScreenViewController` navigation chrome into SwiftUI
  /// when hosted inside a SwiftUI `NavigationStack` (such as `AddFeedSheet` or modal sheets).
  @MainActor
  @Observable
  final class FeedScreenSwiftUIChromeState {
    var title: String
    var hasActiveFilters = false
    var overflowMenuDescriptor: FeedMenuDescriptor
    weak var controller: FeedScreenViewController?

    init(
      uri: ATProtocolURI,
      initialGenerator: AppBskyFeedDefs.GeneratorView?,
      initialTitle: String?,
      hasShowInHome: Bool
    ) {
      let metadata = FeedScreenMetadata(
        generator: initialGenerator?.uri == uri ? initialGenerator : nil,
        initialTitle: initialTitle,
        initialDescription: nil
      )
      self.title = metadata.resolvedTitle
      self.overflowMenuDescriptor = FeedScreenCoordinator.overflowMenuDescriptor(
        metadata: metadata,
        hasShowInHome: hasShowInHome
      )
    }

    func sync(from controller: FeedScreenViewController) {
      self.controller = controller
      let nextTitle = controller.resolvedNavigationTitle
      if self.title != nextTitle {
        self.title = nextTitle
      }
      let nextActiveFilters = controller.hasActiveFilters
      if self.hasActiveFilters != nextActiveFilters {
        self.hasActiveFilters = nextActiveFilters
      }
      let nextDescriptor = controller.overflowMenuDescriptor
      if self.overflowMenuDescriptor != nextDescriptor {
        self.overflowMenuDescriptor = nextDescriptor
      }
    }

    func presentQuickFilters() {
      self.controller?.presentQuickFilterSheet()
    }

    func handleOverflowAction(_ actionID: FeedMenuActionID) {
      self.controller?.handleOverflowMenuAction(actionID)
    }
  }

  /// SwiftUI wrapper around `FeedScreenViewController` for iOS SwiftUI `NavigationStack`
  /// entry points (such as `AddFeedSheet` previews and modal sheets). Mirrors the controller's
  /// title and toolbar controls (Add Feed, Quick Filters, and `FeedMenuDescriptor` overflow menu)
  /// into SwiftUI navigation chrome because UIKit child `navigationItem` updates are ignored
  /// inside SwiftUI's `NavigationStack`.
  struct FeedScreenPreviewRepresentable: View {
    @Environment(\.catbirdTheme) private var catbirdTheme

    @Binding var path: CatbirdNavigationPath
    let uri: ATProtocolURI
    let initialGenerator: AppBskyFeedDefs.GeneratorView?
    let initialTitle: String?
    let initialDescription: String?
    let onShowInHome: (() -> Void)?

    @State private var chrome: FeedScreenSwiftUIChromeState

    init(
      path: Binding<CatbirdNavigationPath>,
      uri: ATProtocolURI,
      initialGenerator: AppBskyFeedDefs.GeneratorView? = nil,
      initialTitle: String? = nil,
      initialDescription: String? = nil,
      onShowInHome: (() -> Void)? = nil
    ) {
      self._path = path
      self.uri = uri
      self.initialGenerator = initialGenerator
      self.initialTitle = initialTitle
      self.initialDescription = initialDescription
      self.onShowInHome = onShowInHome
      self._chrome = State(
        initialValue: FeedScreenSwiftUIChromeState(
          uri: uri,
          initialGenerator: initialGenerator,
          initialTitle: initialTitle,
          hasShowInHome: onShowInHome != nil
        )
      )
    }

    private var isClusterTrendFeed: Bool {
      ClusterTrendItem.isClusterTrendFeedURI(self.uri)
    }

    var body: some View {
      FeedScreenControllerRepresentable(
        path: self.$path,
        uri: self.uri,
        initialGenerator: self.initialGenerator,
        initialTitle: self.initialTitle,
        initialDescription: self.initialDescription,
        onShowInHome: self.onShowInHome,
        chrome: self.chrome
      )
      .navigationTitle(self.chrome.title)
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        if !self.isClusterTrendFeed {
          ToolbarItem(placement: .primaryAction) {
            FeedLibraryButton(
              uri: self.uri,
              displayName: self.chrome.title,
              presentation: .toolbar,
              showsEducation: true
            )
          }
        }
        ToolbarItem(placement: .primaryAction) {
          self.quickFilterButton
        }
        if !self.chrome.overflowMenuDescriptor.isEmpty {
          ToolbarItem(placement: .primaryAction) {
            self.overflowMenu
          }
        }
      }
    }

    private var quickFilterButton: some View {
      let active = self.chrome.hasActiveFilters
      return Button {
        self.chrome.presentQuickFilters()
      } label: {
        Image(
          systemName: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
        )
        .foregroundStyle(
          active ? self.catbirdTheme.accentChrome : self.catbirdTheme.text(.secondary)
        )
      }
      .accessibilityLabel(
        active
          ? String(
            localized: "Feed Filters (Active)",
            comment: "Accessibility label for the feed filter toolbar button when filters are enabled"
          )
          : String(
            localized: "Feed Filters",
            comment: "Accessibility label for the feed filter toolbar button"
          )
      )
      .accessibilityIdentifier("feedScreen.quickFilters")
    }

    private var overflowMenu: some View {
      Menu {
        FeedOverflowMenuContent(descriptor: self.chrome.overflowMenuDescriptor) { actionID in
          self.chrome.handleOverflowAction(actionID)
        }
      } label: {
        Image(systemName: "ellipsis")
          .accessibilityLabel(
            String(
              localized: "Feed Options",
              comment: "Accessibility label for the custom feed overflow menu button."
            )
          )
      }
    }
  }

  private struct FeedScreenControllerRepresentable: UIViewControllerRepresentable {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.platformAgePresenter) private var platformAgePresenter
    @Environment(\.composerTransitionNamespace) private var composerTransitionNamespace
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext

    @Binding var path: CatbirdNavigationPath
    let uri: ATProtocolURI
    let initialGenerator: AppBskyFeedDefs.GeneratorView?
    let initialTitle: String?
    let initialDescription: String?
    let onShowInHome: (() -> Void)?
    let chrome: FeedScreenSwiftUIChromeState

    func makeUIViewController(context: Context) -> FeedScreenViewController {
      let shellEnv = CatbirdShellEnvironment()
      shellEnv.update(
        from: context.environment,
        modelContext: self.modelContext,
        composeOverlayActions: MainComposeOverlayActions(),
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace
      )
      let controller = FeedScreenViewController(
        fetchType: .feed(self.uri),
        appState: self.appState,
        appStateManager: AppStateManager.shared,
        sceneContext: self.sceneContext,
        shellEnvironment: shellEnv,
        pathBinding: self.$path,
        initialGenerator: self.initialGenerator,
        initialTitle: self.initialTitle,
        initialDescription: self.initialDescription,
        onShowInHome: self.onShowInHome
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

    func updateUIViewController(_ uiViewController: FeedScreenViewController, context: Context) {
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
