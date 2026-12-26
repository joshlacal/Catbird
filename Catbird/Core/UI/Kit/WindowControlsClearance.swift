import SwiftUI

/// Moves a top bar clear of the window controls of a resizable iPad window.
struct WindowControlsClearance: ViewModifier {
  func body(content: Content) -> some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      content.containerCornerOffset(.leading, sizeToFit: true)
    } else {
      content
    }
  }
}
