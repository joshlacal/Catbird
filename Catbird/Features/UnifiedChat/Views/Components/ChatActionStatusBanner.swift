import Observation
import SwiftUI

@MainActor
@Observable
final class ChatActionStatusUIState {
  var status: ChatActionStatus?
}

struct ChatActionStatusBannerHostView: View {
  let state: ChatActionStatusUIState
  let onDismiss: () -> Void

  var body: some View {
    if let status = state.status {
      ChatActionStatusBanner(status: status, onDismiss: onDismiss)
    }
  }
}

/// Shared transient glass status pill for message actions (reactions, edits, unsends, deletes).
struct ChatActionStatusBanner: View {
  @Environment(\.catbirdTheme) private var theme

  let status: ChatActionStatus
  let onDismiss: () -> Void

  var body: some View {
    HStack(spacing: Space.sm) {
      Label {
        Text(status.message)
      } icon: {
        Image(systemName: status.systemImage)
          .foregroundStyle(status.tone == .failure ? theme.semantic(.danger) : theme.semantic(.success))
      }
      .appFont(AppTextRole.footnote)

      Button(action: onDismiss) {
        Image(systemName: "xmark")
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(theme.text(.secondary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text(
          "Dismiss status",
          comment: "Accessibility label for dismissing the chat action status banner"
        )
      )
    }
    .padding(.leading, Space.md)
    .padding(.trailing, Space.xs)
    .catbirdGlass(.regular, in: Capsule())
    .accessibilityLabel(Text(status.message))
    .accessibilityIdentifier("chat-action-status")
    .transition(.opacity)
  }
}
