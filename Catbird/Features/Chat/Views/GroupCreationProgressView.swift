import SwiftUI

/// Covers New Message while a group is being made.
struct GroupCreationProgressView: View {
  let isEncrypted: Bool
  /// The step being worked on, when there is more than one.
  let progress: String

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: Space.lg) {
      BirdSpinner(mood: .thinking)

      VStack(spacing: Space.sm) {
        title
          .appFont(AppTextRole.prominentHeading)
          .foregroundStyle(theme.text(.primary))
          .accessibilityAddTraits(.isHeader)
        if !progress.isEmpty {
          Text(progress)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
      }
      .multilineTextAlignment(.center)
    }
    .padding(Space.x3l)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.surface(.canvas))
  }

  private var title: Text {
    isEncrypted ? Text("Creating Secure Group") : Text("Creating Group Chat")
  }
}

#Preview("Bluesky group") {
  GroupCreationProgressView(isEncrypted: false, progress: "")
}

#Preview("Encrypted group") {
  GroupCreationProgressView(isEncrypted: true, progress: "Setting up secure group…")
}
