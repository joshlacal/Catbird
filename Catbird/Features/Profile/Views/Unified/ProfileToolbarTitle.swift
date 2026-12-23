import SwiftUI

/// Mac toolbar items draw their own background even when their label is transparent.
/// Insert the whole title only once the name in the profile header has scrolled out of sight.
struct ProfileToolbarTitle<Title: View>: ToolbarContent {
  let isVisible: Bool
  let title: Title

  var body: some ToolbarContent {
    #if os(macOS)
      if isVisible {
        ToolbarItem(placement: .principal) { title.padding(.horizontal, Space.md) }
      }
    #else
      ToolbarItem(placement: .principal) {
        title
          .opacity(isVisible ? 1 : 0)
          .catbirdAnimation(MotionIntent.enter, value: isVisible)
          .accessibilityHidden(!isVisible)
      }
    #endif
  }
}
