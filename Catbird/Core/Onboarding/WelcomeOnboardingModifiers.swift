import SwiftUI

/// Gives the macOS sheet a usable size; a no-op elsewhere.
struct WelcomeSheetFrameModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 680, idealWidth: 740, minHeight: 560, idealHeight: 600)
    #else
      content
    #endif
  }
}

struct WelcomeInlineToolbarTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
