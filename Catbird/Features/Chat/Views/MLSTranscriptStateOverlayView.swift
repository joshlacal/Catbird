import SwiftUI

/// Shared empty and retryable load-failure overlay for encrypted MLS transcripts on iOS and macOS.
struct MLSTranscriptStateOverlayView: View {
  let state: MLSConversationDetailController.TranscriptOverlayState
  let onRetry: () -> Void

  var body: some View {
    switch state {
    case .none:
      EmptyView()
    case .empty:
      CatbirdEmptyState(
        "Say Hello",
        message: "Messages are end-to-end encrypted.",
        mood: .curious
      )
      .fixedSize(horizontal: false, vertical: true)
    case .interrupted:
      ErrorStateView(
        message: String(
          localized: "Try again to load this conversation.",
          comment: "Error state message when an encrypted conversation stopped loading before it finished."
        ),
        title: String(
          localized: "Messages Not Loaded",
          comment: "Error state title when an encrypted conversation stopped loading before it finished."
        ),
        style: .overlay,
        supportCategory: .encryptedChat,
        retryAction: onRetry
      )
      .fixedSize(horizontal: false, vertical: true)
    case .failed(let message):
      ErrorStateView(
        message: message,
        title: String(
          localized: "Couldn’t Load Messages",
          comment: "Error state title when encrypted messages fail to load."
        ),
        systemImage: "wifi.exclamationmark",
        style: .overlay,
        supportCategory: .encryptedChat,
        retryAction: onRetry
      )
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}
