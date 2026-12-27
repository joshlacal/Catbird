import SwiftUI

/// The system's large content viewer, which only iPhone and iPad have.
struct StoryLargeContentViewerModifier: ViewModifier {
  let title: LocalizedStringKey
  let systemImage: String

  func body(content: Content) -> some View {
    #if os(iOS)
      content.accessibilityShowsLargeContentViewer {
        Label(title, systemImage: systemImage)
      }
    #else
      content
    #endif
  }
}
