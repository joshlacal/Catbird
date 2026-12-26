import SwiftUI

/// Keeps the picture out of the app switcher.
struct CircleStoryPrivacyCover: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    ZStack {
      theme.surface(.canvas).ignoresSafeArea()
      Image(systemName: "lock.fill")
        .appFont(AppTextRole.largeTitle)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityLabel(Text("Story hidden", comment: "Spoken while the story is covered."))
    }
    .accessibilityIdentifier("circles.story.cover")
  }
}
