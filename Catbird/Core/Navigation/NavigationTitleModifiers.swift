import SwiftUI

struct NavigationBarLargeTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.large)
    #else
      content
    #endif
  }
}

struct ListFeedTitleModifier: ViewModifier {
  let isFeed: Bool

  func body(content: Content) -> some View {
    if isFeed {
      let titled = content.navigationTitle(Text("List", comment: "Navigation bar title when viewing a user list feed."))
      #if os(iOS)
        titled.toolbarTitleDisplayMode(.inline)
      #else
        titled
      #endif
    } else {
      content
    }
  }
}
