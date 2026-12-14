#if os(iOS)
import Petrel
import SwiftUI
import UIKit

// MARK: - SwiftUI Integration
struct ThreadViewControllerRepresentable: UIViewControllerRepresentable {
  @Environment(AppState.self) private var appState: AppState
  @Environment(SceneNavigationContext.self) private var sceneContext
  let postURI: ATProtocolURI
    @Binding var path: CatbirdNavigationPath
  let visibilityContext: PostVisibilityContext
  let onAnchorPostChanged: ((AppBskyFeedDefs.PostView?) -> Void)?

  init(
      postURI: ATProtocolURI,
      path: Binding<CatbirdNavigationPath>,
      visibilityContext: PostVisibilityContext = .public,
      onAnchorPostChanged: ((AppBskyFeedDefs.PostView?) -> Void)? = nil
    ) {
    self.postURI = postURI
    self._path = path
    self.visibilityContext = visibilityContext
    self.onAnchorPostChanged = onAnchorPostChanged
  }

  func makeUIViewController(context: Context) -> ThreadViewController {
    let controller = ThreadViewController(
      appState: appState,
      sceneContext: sceneContext,
      postURI: postURI,
      path: $path,
      visibilityContext: visibilityContext
    )
    controller.onAnchorPostChanged = onAnchorPostChanged
    context.coordinator.lastSortOrder = appState.appSettings.threadSortOrder
    context.coordinator.lastThreadedReplies = appState.appSettings.threadedReplies
    return controller
  }
  func updateUIViewController(_ uiViewController: ThreadViewController, context: Context) {
    uiViewController.onAnchorPostChanged = onAnchorPostChanged
    uiViewController.updateSceneContext(sceneContext)
    let currentSort = appState.appSettings.threadSortOrder
    let currentThreaded = appState.appSettings.threadedReplies

    if !context.coordinator.lastSortOrder.isEmpty && context.coordinator.lastSortOrder != currentSort {
      uiViewController.reloadThreadFromSettingsChange()
    }
    context.coordinator.lastSortOrder = currentSort

    // Linear and tree layouts fetch different reply shapes, so a layout
    // change refetches rather than re-laying out the loaded replies.
    if context.coordinator.lastThreadedReplies != currentThreaded {
      context.coordinator.lastThreadedReplies = currentThreaded
      uiViewController.reloadThreadFromSettingsChange()
    }
  }

  static func dismantleUIViewController(_ uiViewController: ThreadViewController, coordinator: Coordinator) {
    uiViewController.tearDown()
  }

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  class Coordinator {
    var lastSortOrder: String = ""
    var lastThreadedReplies: Bool = false
  }
}
#endif
