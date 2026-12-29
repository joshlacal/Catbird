//
//  PinDetailPaneMenuButton.swift
//  Catbird
//
//  Reusable SwiftUI menu item for opening or replacing the >= 800pt Pinned Detail Pane.
//

import Petrel
import SwiftUI

struct PinDetailPaneMenuButton: View {
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?

  let post: AppBskyFeedDefs.PostView
  let visibilityContext: PostVisibilityContext

  var body: some View {
    if let sceneContext, sceneContext.canPinDetailPane {
      Button {
        let route: CatbirdRoute
        switch visibilityContext {
        case .public:
          route = .destination(.post(post.uri))
        case .circle(let circle):
          route = .destination(.circlePost(post.uri, circle))
        }
        sceneContext.openInPinnedPane(route, authorHandle: post.author.handle.description)
      } label: {
        Label(
          sceneContext.isDetailPanePinned
            ? String(
              localized: "Replace Pinned Pane",
              comment: "Post menu item to replace the pinned detail pane with this post."
            )
            : String(
              localized: "Open in Pinned Pane",
              comment: "Post menu item to open this post in the pinned detail pane."
            ),
          systemImage: "pin"
        )
      }

      Divider()
    }
  }
}
