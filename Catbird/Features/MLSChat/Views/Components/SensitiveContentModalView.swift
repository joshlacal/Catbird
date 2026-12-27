import SwiftUI

struct SensitiveContentModalView: View {
  let image: PlatformImage
  let canReveal: Bool
  let onReveal: () -> Void
  let onDismiss: () -> Void
  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    NavigationStack {
      VStack(spacing: Space.xxl) {
        Image(systemName: "exclamationmark.triangle.fill")
          .catbirdSymbol(.hero)
          .foregroundStyle(catbirdTheme.semantic(.warning))

        Text("This image may contain sensitive content")
          .appFont(AppTextRole.headline)
          .multilineTextAlignment(.center)

        if canReveal {
          Text("Someone sent you an image that may not be appropriate. You can choose to view it or go back.")
            .appFont(AppTextRole.body)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        } else {
          Text("This image has been hidden because it may contain nudity or adult content.")
            .appFont(AppTextRole.body)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }

        Spacer()

        VStack(spacing: Space.md) {
          Button("Go Back", role: .cancel, action: onDismiss)
            .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

          if canReveal {
            Button("Show Image", action: onReveal)
              .appFont(AppTextRole.callout)
              .foregroundStyle(.secondary)
          }
        }
      }
      .padding(Space.x3l)
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
    }
  }
}
